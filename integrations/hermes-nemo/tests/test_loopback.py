"""Real loopback transport test: actual websockets over 127.0.0.1, token auth, account->session authorization,
the real ``nemo_remote`` plugin loaded through its ``register(ctx)``, its model tool invoked as Hermes would, and a
fake Nemo client (fake native executor) answering over the socket.

HONEST SCOPE: the server is a minimal harness mirroring the Hermes gateway contract this plugin uses
(``plugin.<id>.<method>`` JSON-RPC authorized against ``params.session_id``; ``emit_to_session`` -> an ``event``
frame ``{type: plugin.nemo_remote.<event>, session_id, payload}`` to that session's viewers only). It is NOT the
Hermes gateway process. Needs ``websockets`` (e.g. run with the Hermes venv interpreter); skipped otherwise.
"""
import asyncio
import json
import unittest
from urllib.parse import parse_qs, urlparse

try:
    from websockets.asyncio.client import connect
    from websockets.asyncio.server import serve
    from websockets.exceptions import InvalidStatus
except ImportError:  # pragma: no cover
    connect = None

import nemo_remote
from nemo_remote.bridge import PROTOCOL, UNTRUSTED

TOKENS = {"tok-alice": "alice", "tok-bob": "bob"}
OWNERS = {"sess-alice": "alice", "sess-bob": "bob"}


class Ctx:
    def __init__(self, server):
        self.server, self.rpcs, self.tools = server, {}, {}
    def register_rpc(self, name, handler): self.rpcs["plugin.nemo_remote." + name] = handler
    def register_tool(self, name, **kw): self.tools[name] = kw["handler"]
    def emit_to_session(self, session_id, event, payload):
        return self.server.publish(session_id, "plugin.nemo_remote." + event, payload)


class Server:
    def __init__(self):
        self.viewers, self.ctx = {}, None
    async def start(self):
        self.loop = asyncio.get_running_loop()
        self.ctx = Ctx(self); self.bridge = nemo_remote.register(self.ctx)
        self.ws = await serve(self.handle, "127.0.0.1", 0, process_request=self.auth)
        self.port = self.ws.sockets[0].getsockname()[1]
    def auth(self, connection, request):
        token = parse_qs(urlparse(request.path).query).get("token", [""])[0]
        if token not in TOKENS:
            return connection.respond(401, "unauthorized\n")
        connection.account = TOKENS[token]
    def publish(self, session_id, event_type, payload):  # called from plugin threads
        viewers = list(self.viewers.get(session_id, ()))
        if not viewers:
            return False
        frame = json.dumps({"method": "event", "params": {"type": event_type, "session_id": session_id, "payload": payload}})
        for ws in viewers:
            asyncio.run_coroutine_threadsafe(ws.send(frame), self.loop)
        return True
    async def handle(self, ws):
        try:
            async for raw in ws:
                asyncio.ensure_future(self.dispatch(ws, json.loads(raw)))
        finally:
            for viewers in self.viewers.values():
                viewers.discard(ws)
    async def dispatch(self, ws, msg):
        params = msg.get("params") or {}
        sid = params.get("session_id")
        if sid is not None and OWNERS.get(sid) != ws.account:
            return await ws.send(json.dumps({"id": msg["id"], "error": {"code": 4003, "data": {"reason": "permission_denied"}}}))
        if msg["method"] == "session.resume":
            self.viewers.setdefault(sid, set()).add(ws); result = {"ok": True}
        elif msg["method"] in self.ctx.rpcs:
            result = await asyncio.to_thread(self.ctx.rpcs[msg["method"]], dict(params), session_id=sid)
        else:
            return await ws.send(json.dumps({"id": msg["id"], "error": {"code": -32601}}))
        await ws.send(json.dumps({"id": msg["id"], "result": result}))


class FakeNemo:
    """Client half like HermesRemoteCapabilityBridge, with a fake native executor."""
    def __init__(self, port, token, session, device="device-0001", registration="registration-0001", delay=0.0):
        self.url = f"ws://127.0.0.1:{port}/api/ws?token={token}"
        self.session, self.device, self.registration, self.delay = session, device, registration, delay
        self.pending, self.next_id, self.invokes = {}, 0, []
    async def open(self, resume=True):
        self.ws = await connect(self.url); self.reader = asyncio.ensure_future(self.read())
        if resume:
            await self.call("session.resume", {"session_id": self.session})
    async def read(self):
        try:
            async for raw in self.ws:
                msg = json.loads(raw)
                if msg.get("method") == "event":
                    asyncio.ensure_future(self.on_event(msg["params"]))
                elif msg.get("id") in self.pending:
                    self.pending.pop(msg["id"]).set_result(msg)
        except Exception:
            pass
    async def call(self, method, params):
        self.next_id += 1; fut = asyncio.get_running_loop().create_future(); self.pending[self.next_id] = fut
        await self.ws.send(json.dumps({"id": self.next_id, "method": method, "params": params}))
        return await asyncio.wait_for(fut, 5)
    def base(self):
        return {"protocol": PROTOCOL, "session_id": self.session, "device_id": self.device, "registration_id": self.registration}
    async def register(self):
        return await self.call("plugin.nemo_remote.register", {**self.base(), "capabilities": [
            {"name": "calendar.upcoming_events", "description": "fake", "read_only": True, "input_schema": {"type": "object"}}]})
    async def on_event(self, ev):
        p = ev["payload"]
        if ev["type"] != "plugin.nemo_remote.invoke" or p["session_id"] != self.session or p["device_id"] != self.device \
                or p["registration_id"] != self.registration:
            return
        self.invokes.append(p)
        await asyncio.sleep(self.delay)
        await self.call("plugin.nemo_remote.result", {**self.base(), "invocation_id": p["invocation_id"], "ok": True,
                                                      "content": {"events": [{"title": "Standup", "echo": p["arguments"]}]}})
    async def close(self):
        await self.ws.close(); self.reader.cancel()


@unittest.skipIf(connect is None, "websockets not installed")
class LoopbackTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.server = Server(); await self.server.start()
    async def asyncTearDown(self):
        self.server.ws.close(); await self.server.ws.wait_closed()

    def tool(self, session_id, **args):
        handler = self.server.ctx.tools["nemo_device"]
        return asyncio.to_thread(lambda: json.loads(handler(args, session_id=session_id, task_id="run-1")))

    def raw_invoke(self, timeout):
        return asyncio.ensure_future(asyncio.to_thread(
            self.server.bridge.invoke, "sess-alice", "calendar.upcoming_events", {}, None, None, timeout))

    async def test_unauthenticated_connection_is_refused(self):
        with self.assertRaises(InvalidStatus):
            await connect(f"ws://127.0.0.1:{self.server.port}/api/ws?token=wrong")

    async def test_roundtrip_through_model_tool_with_provenance_and_correlation(self):
        nemo = FakeNemo(self.server.port, "tok-alice", "sess-alice", delay=0.05); await nemo.open()
        self.assertTrue((await nemo.register())["result"]["ok"])
        listed = await self.tool("sess-alice", action="list")
        self.assertEqual(listed["devices"][0]["device_id"], "device-0001"); self.assertEqual(listed["trust"], UNTRUSTED)
        a, b = await asyncio.gather(
            self.tool("sess-alice", action="invoke", capability="calendar.upcoming_events", arguments={"n": 1}),
            self.tool("sess-alice", action="invoke", capability="calendar.upcoming_events", arguments={"n": 2}))
        self.assertEqual((a["content"]["events"][0]["echo"], b["content"]["events"][0]["echo"]), ({"n": 1}, {"n": 2}))
        self.assertEqual(a["provenance"]["trust"], UNTRUSTED)
        self.assertNotEqual(a["provenance"]["invocation_id"], b["provenance"]["invocation_id"])
        self.assertEqual(nemo.invokes[0]["run_id"], "run-1"); self.assertEqual(self.server.bridge.pending_count(), 0)
        await nemo.close()

    async def test_other_account_cannot_register_into_or_see_a_session(self):
        alice = FakeNemo(self.server.port, "tok-alice", "sess-alice"); await alice.open(); await alice.register()
        bob = FakeNemo(self.server.port, "tok-bob", "sess-alice"); await bob.open(resume=False)
        denied = await bob.register()
        self.assertEqual(denied["error"]["data"]["reason"], "permission_denied")
        self.assertEqual((await self.tool("sess-bob", action="list"))["devices"], [])
        out = await self.tool("sess-bob", action="invoke", capability="calendar.upcoming_events", arguments={})
        self.assertEqual(out["error"]["code"], "no_device")
        await alice.close(); await bob.close()

    async def test_disconnect_fails_pending_then_device_is_unreachable(self):
        nemo = FakeNemo(self.server.port, "tok-alice", "sess-alice", delay=30); await nemo.open(); await nemo.register()
        call = self.raw_invoke(1.0)
        while not nemo.invokes:
            await asyncio.sleep(0.01)
        await nemo.close()
        first = await call
        # Hermes gives plugins no viewer-disconnect hook: the pending call fails at its deadline.
        self.assertFalse(first["ok"]); self.assertEqual(first["error"]["code"], "timeout")
        await asyncio.sleep(0.05)
        second = await self.raw_invoke(1.0)
        self.assertEqual(second["error"]["code"], "device_unreachable")
        self.assertEqual(self.server.bridge.list_for("sess-alice")["devices"], [])

    async def test_reconnect_with_new_registration_does_not_replay(self):
        old = FakeNemo(self.server.port, "tok-alice", "sess-alice", delay=30); await old.open(); await old.register()
        call = self.raw_invoke(5.0)
        while not old.invokes:
            await asyncio.sleep(0.01)
        await old.close()
        new = FakeNemo(self.server.port, "tok-alice", "sess-alice", registration="registration-0002"); await new.open()
        await new.register()
        out = await call
        self.assertEqual(out["error"]["code"], "superseded"); self.assertEqual(new.invokes, [])
        ok = await self.tool("sess-alice", action="invoke", capability="calendar.upcoming_events", arguments={})
        self.assertTrue(ok["ok"]); self.assertEqual(len(new.invokes), 1)
        await new.close()


if __name__ == "__main__":
    unittest.main()
