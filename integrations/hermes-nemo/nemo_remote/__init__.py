"""Hermes plugin ``nemo_remote``: read-only capabilities of a Nemo Mac connected to *this* session.

Transport: Nemo's existing authenticated outbound gateway socket. Nemo calls the plugin RPCs
``plugin.nemo_remote.register|withdraw|result`` (Hermes authorizes each call against the named
session); the plugin pushes ``plugin.nemo_remote.invoke|cancel`` to that session's viewers only
(``ctx.emit_to_session``). No listener on Nemo, no shared filesystem, no global device registry.
"""
from __future__ import annotations

from .bridge import TOOL_NAME, Bridge, BridgeError, tool_schema

__all__ = ["register", "Bridge", "BridgeError"]


def _rpc(fn):
    def handler(params, *, session_id=None, **_):
        try:
            return fn(params, session_id)
        except BridgeError as exc:
            return {"ok": False, "error": {"code": exc.code, "message": str(exc)}}
    return handler


def hermes_resolver(ctx):
    """Canonical conversation id via Hermes' own resolver (``gateway.session_plugin_rpc._live``: the
    conversation id itself, or the id its resident agent currently has after compression), looked up in
    the plugin's OWN profile authority exactly as ``ctx.emit_to_session`` does. Never searches other
    profiles. Unknown / no runner / older Hermes -> the id unchanged."""
    def resolve(session_id):
        try:
            from gateway import run_api
            from gateway.session_authorities import active_authority
            from gateway.session_plugin_rpc import _live
            from hermes_cli.plugins_loader import _plugin_home_scope
        except ImportError:
            return session_id
        runner = getattr(run_api, "_ACTIVE_RUNNER", None)
        home = getattr(getattr(ctx, "_manager", None), "owner_home", None)
        if runner is None or home is None:
            return session_id
        with _plugin_home_scope(home):
            authority = active_authority(runner)
            found = _live(authority, session_id) if authority is not None else None
        return found[0] if found else session_id
    return resolve


def register(ctx):
    bridge = Bridge(emit=lambda session_id, event, payload: bool(ctx.emit_to_session(session_id, event, payload)),
                    resolve=hermes_resolver(ctx))
    ctx.register_rpc("register", _rpc(bridge.register))
    ctx.register_rpc("withdraw", _rpc(bridge.withdraw))
    ctx.register_rpc("result", _rpc(bridge.result))
    ctx.register_tool(name=TOOL_NAME, toolset="nemo_remote", schema=tool_schema(), handler=bridge.tool_handler,
                      description="Read-only data from the user's connected Nemo Mac", emoji="🖥️")
    return bridge
