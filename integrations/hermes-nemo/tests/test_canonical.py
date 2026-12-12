"""Compression gives the resident agent a new session id; Nemo stays registered on the conversation id."""
import contextlib
import json
import sys
import types
import unittest

import nemo_remote
from nemo_remote.bridge import PROTOCOL, Bridge

CONV, AGENT, OTHER = "conversation-1", "agent-after-compress", "other-profile-sess"
CAP = {"name": "calendar.upcoming_events", "read_only": True, "input_schema": {"type": "object"}}


def reg(bridge, sid):
    return bridge.register({"protocol": PROTOCOL, "device_id": "device000", "registration_id": "register00",
                            "capabilities": [CAP]}, sid)


class CanonicalBridgeTests(unittest.TestCase):
    def test_agent_id_after_compression_discovers_and_invokes_same_registration(self):
        emitted = []
        holder = {}

        def emit(sid, event, payload):
            emitted.append((sid, event))
            if event == "invoke":
                b = holder["b"]
                import threading
                threading.Thread(target=lambda: b.result({"protocol": PROTOCOL, "device_id": payload["device_id"],
                    "registration_id": payload["registration_id"], "invocation_id": payload["invocation_id"],
                    "ok": True, "content": {"events": []}}, CONV)).start()
            return True
        b = Bridge(emit=emit, resolve=lambda s: CONV if s in (CONV, AGENT) else s)
        holder["b"] = b
        self.assertTrue(reg(b, CONV)["ok"])
        listed = json.loads(b.tool_handler({"action": "list"}, session_id=AGENT))
        self.assertEqual(listed["devices"][0]["device_id"], "device000")
        out = json.loads(b.tool_handler({"action": "invoke", "capability": "calendar.upcoming_events"}, session_id=AGENT))
        self.assertTrue(out["ok"], out)
        self.assertEqual(emitted[0], (CONV, "invoke"))  # event goes to the viewers' conversation id

    def test_unresolved_or_failing_resolver_never_widens_scope(self):
        b = Bridge(emit=lambda *a: True, resolve=lambda s: None)
        reg(b, CONV)
        self.assertEqual(b.list_for(OTHER)["devices"], [])
        b2 = Bridge(emit=lambda *a: True, resolve=lambda s: 1 / 0)
        reg(b2, CONV)
        self.assertEqual(b2.list_for(AGENT)["devices"], [])
        self.assertEqual(len(b2.list_for(CONV)["devices"]), 1)


class HermesResolverTests(unittest.TestCase):
    """Exercises hermes_resolver against stand-ins of the exact Hermes symbols it uses."""
    def setUp(self):
        self.saved = {k: sys.modules.get(k) for k in
                      ("gateway", "gateway.run_api", "gateway.session_authorities", "gateway.session_plugin_rpc",
                       "hermes_cli", "hermes_cli.plugins_loader")}
        self.scopes = []
        profiles = {"/home/work": {"sessions": {CONV: AGENT}}, "/home/other": {"sessions": {OTHER: "agent-x"}}}
        current = {}

        @contextlib.contextmanager
        def scope(home):
            self.scopes.append(home); current["home"] = home
            try: yield
            finally: current.pop("home")

        def live(authority, sid):
            for conv, agent in authority["sessions"].items():
                if sid in (conv, agent): return conv, object()
            return None
        mods = {"gateway": types.ModuleType("gateway"), "gateway.run_api": types.ModuleType("r"),
                "gateway.session_authorities": types.ModuleType("a"), "gateway.session_plugin_rpc": types.ModuleType("p"),
                "hermes_cli": types.ModuleType("h"), "hermes_cli.plugins_loader": types.ModuleType("l")}
        mods["gateway.run_api"]._ACTIVE_RUNNER = object()
        mods["gateway.session_authorities"].active_authority = lambda runner: profiles.get(current.get("home"))
        mods["gateway.session_plugin_rpc"]._live = live
        mods["hermes_cli.plugins_loader"]._plugin_home_scope = scope
        for k, m in mods.items(): sys.modules[k] = m
        mods["gateway"].run_api = mods["gateway.run_api"]

    def tearDown(self):
        for k, m in self.saved.items():
            if m is None: sys.modules.pop(k, None)
            else: sys.modules[k] = m

    def ctx(self, home):
        return types.SimpleNamespace(_manager=types.SimpleNamespace(owner_home=home))

    def test_resolves_in_plugin_profile_only(self):
        resolve = nemo_remote.hermes_resolver(self.ctx("/home/work"))
        self.assertEqual(resolve(AGENT), CONV)
        self.assertEqual(resolve(CONV), CONV)
        self.assertEqual(resolve("agent-x"), "agent-x")  # other profile's session is never searched
        self.assertEqual(set(self.scopes), {"/home/work"})

    def test_no_runner_is_identity(self):
        sys.modules["gateway.run_api"]._ACTIVE_RUNNER = None
        self.assertEqual(nemo_remote.hermes_resolver(self.ctx("/home/work"))(AGENT), AGENT)


if __name__ == "__main__":
    unittest.main()
