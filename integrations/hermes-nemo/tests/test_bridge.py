import json
import threading
import time
import unittest

from nemo_remote.bridge import (MAX_ARGUMENT_BYTES, MAX_RESULT_BYTES, PROTOCOL, UNTRUSTED, Bridge, BridgeError)

DEV, REG, SID = "mac-device-0001", "registration-0001", "session-A"
CAP = {"name": "calendar.upcoming_events", "description": "Upcoming events", "read_only": True,
       "input_schema": {"type": "object"}}


class Device:
    """Fake Nemo: answers invoke events through bridge.result, like the Swift client would."""
    def __init__(self, bridge, mode="ok", session=SID):
        self.bridge, self.mode, self.session, self.seen, self.cancels = bridge, mode, session, [], []

    def emit(self, session_id, event, payload):
        if event == "cancel":
            self.cancels.append(payload["invocation_id"]); return True
        self.seen.append((session_id, payload))
        if self.mode == "offline":
            return False
        if self.mode == "silent":
            return True
        def answer():
            body = {"protocol": PROTOCOL, "device_id": payload["device_id"],
                    "registration_id": payload["registration_id"], "invocation_id": payload["invocation_id"]}
            if self.mode == "denied":
                body.update(ok=False, error={"code": "permission_denied", "message": "Calendar access denied"})
            elif self.mode == "huge":
                body.update(ok=True, content="x" * (MAX_RESULT_BYTES + 10))
            else:
                body.update(ok=True, content={"events": [{"title": "Standup"}]})
            try:
                self.bridge.result(body, session_id)
            except BridgeError as exc:
                self.last_error = exc.code
        threading.Thread(target=answer).start()
        return True


def make(mode="ok"):
    holder = {}
    bridge = Bridge(emit=lambda s, e, p: holder["dev"].emit(s, e, p))
    holder["dev"] = Device(bridge, mode)
    return bridge, holder["dev"]


def reg(bridge, session=SID, device=DEV, registration=REG, caps=None):
    return bridge.register({"protocol": PROTOCOL, "device_id": device, "registration_id": registration,
                            "capabilities": caps or [CAP]}, session)


class BridgeTests(unittest.TestCase):
    def test_roundtrip_has_provenance_and_untrusted_label(self):
        b, dev = make(); reg(b)
        out = b.invoke(SID, "calendar.upcoming_events", {"days": 1}, run_id="run-1", timeout=2)
        self.assertTrue(out["ok"]); self.assertEqual(out["content"]["events"][0]["title"], "Standup")
        self.assertEqual(out["provenance"]["trust"], UNTRUSTED)
        self.assertEqual(out["provenance"]["device_id"], DEV)
        sent = dev.seen[0][1]
        for key in ("protocol", "invocation_id", "session_id", "run_id", "device_id", "deadline_ms", "max_result_bytes"):
            self.assertIn(key, sent)
        self.assertEqual(sent["run_id"], "run-1"); self.assertEqual(b.pending_count(), 0)

    def test_other_session_cannot_see_or_invoke(self):
        b, _ = make(); reg(b)
        self.assertEqual(b.list_for("session-B")["devices"], [])
        with self.assertRaises(BridgeError) as e:
            b.invoke("session-B", "calendar.upcoming_events", {}, timeout=1)
        self.assertEqual(e.exception.code, "no_device")

    def test_result_from_wrong_session_or_device_is_refused(self):
        b, dev = make("silent"); reg(b)
        t = threading.Thread(target=lambda: setattr(self, "out", b.invoke(SID, "calendar.upcoming_events", {}, timeout=1)))
        t.start(); time.sleep(0.1)
        inv = dev.seen[0][1]["invocation_id"]
        for sid, did in (("session-B", DEV), (SID, "other-device-01")):
            with self.assertRaises(BridgeError) as e:
                b.result({"protocol": PROTOCOL, "device_id": did, "registration_id": REG, "invocation_id": inv,
                          "ok": True, "content": "spoof"}, sid)
            self.assertEqual(e.exception.code, "unknown_invocation")
        t.join(); self.assertEqual(self.out["error"]["code"], "timeout")

    def test_requires_session(self):
        b, _ = make()
        with self.assertRaises(BridgeError) as e:
            reg(b, session=None)
        self.assertEqual(e.exception.code, "session_required")

    def test_write_capability_refused(self):
        b, _ = make()
        with self.assertRaises(BridgeError) as e:
            reg(b, caps=[{**CAP, "read_only": False}])
        self.assertEqual(e.exception.code, "write_capability_refused")

    def test_withdraw_opt_out_removes_capabilities(self):
        b, _ = make(); reg(b)
        self.assertTrue(b.withdraw({"protocol": PROTOCOL, "device_id": DEV, "registration_id": REG}, SID)["withdrawn"])
        self.assertEqual(b.list_for(SID)["devices"], [])
        with self.assertRaises(BridgeError):
            b.invoke(SID, "calendar.upcoming_events", {}, timeout=1)

    def test_timeout_sends_cancel_and_clears_state(self):
        b, dev = make("silent"); reg(b)
        out = b.invoke(SID, "calendar.upcoming_events", {}, timeout=0.2)
        self.assertEqual(out["error"]["code"], "timeout")
        self.assertEqual(dev.cancels, [out["provenance"]["invocation_id"]]); self.assertEqual(b.pending_count(), 0)

    def test_duplicate_result_is_rejected_not_reapplied(self):
        b, dev = make(); reg(b)
        out = b.invoke(SID, "calendar.upcoming_events", {}, timeout=2)
        time.sleep(0.05)
        with self.assertRaises(BridgeError) as e:
            b.result({"protocol": PROTOCOL, "device_id": DEV, "registration_id": REG,
                      "invocation_id": out["provenance"]["invocation_id"], "ok": True, "content": "again"}, SID)
        self.assertEqual(e.exception.code, "unknown_invocation")

    def test_malformed_and_oversized(self):
        b, _ = make()
        for bad in ("nope", {"protocol": "v0"}, {"protocol": PROTOCOL, "device_id": "x"}):
            with self.assertRaises(BridgeError):
                b.register(bad, SID)
        reg(b)
        with self.assertRaises(BridgeError) as e:
            b.invoke(SID, "calendar.upcoming_events", {"x": "y" * MAX_ARGUMENT_BYTES}, timeout=1)
        self.assertEqual(e.exception.code, "payload_too_large")
        with self.assertRaises(BridgeError) as e:
            b.invoke(SID, "shell.run", {}, timeout=1)
        self.assertEqual(e.exception.code, "no_device")

    def test_oversized_result(self):
        b, dev = make("huge"); reg(b)
        out = b.invoke(SID, "calendar.upcoming_events", {}, timeout=2)
        self.assertEqual(out["error"]["code"], "result_too_large")

    def test_permission_denied_is_structured(self):
        b, _ = make("denied"); reg(b)
        out = b.invoke(SID, "calendar.upcoming_events", {}, timeout=2)
        self.assertEqual(out["error"], {"code": "permission_denied", "message": "Calendar access denied"})

    def test_withdraw_fails_pending_immediately(self):
        b, _ = make("silent"); reg(b)
        box = {}
        t = threading.Thread(target=lambda: box.update(out=b.invoke(SID, "calendar.upcoming_events", {}, timeout=10)))
        start = time.monotonic(); t.start(); time.sleep(0.1)
        b.withdraw({"protocol": PROTOCOL, "device_id": DEV, "registration_id": REG}, SID); t.join()
        self.assertEqual(box["out"]["error"]["code"], "withdrawn"); self.assertLess(time.monotonic() - start, 2)

    def test_reconnect_does_not_replay(self):
        b, dev = make("silent"); reg(b)
        box = {}
        t = threading.Thread(target=lambda: box.update(out=b.invoke(SID, "calendar.upcoming_events", {}, timeout=10)))
        t.start(); time.sleep(0.1)
        reg(b, registration="registration-0002"); t.join()
        self.assertEqual(box["out"]["error"]["code"], "superseded"); self.assertEqual(len(dev.seen), 1)

    def test_offline_viewer_drops_device(self):
        b, _ = make("offline"); reg(b)
        self.assertEqual(b.invoke(SID, "calendar.upcoming_events", {}, timeout=1)["error"]["code"], "device_unreachable")
        self.assertEqual(b.list_for(SID)["devices"], [])

    def test_concurrency_bounded(self):
        b, _ = make("silent"); reg(b)
        threads = [threading.Thread(target=lambda: b.invoke(SID, "calendar.upcoming_events", {}, timeout=0.5)) for _ in range(4)]
        for t in threads: t.start()
        time.sleep(0.1)
        with self.assertRaises(BridgeError) as e:
            b.invoke(SID, "calendar.upcoming_events", {}, timeout=0.5)
        self.assertEqual(e.exception.code, "busy")
        for t in threads: t.join()

    def test_tool_handler_json(self):
        b, _ = make(); reg(b)
        listed = json.loads(b.tool_handler({"action": "list"}, session_id=SID))
        self.assertEqual(listed["devices"][0]["capabilities"][0]["name"], "calendar.upcoming_events")
        self.assertEqual(json.loads(b.tool_handler({"action": "list"}, session_id=None))["error"]["code"], "session_required")


if __name__ == "__main__":
    unittest.main()
