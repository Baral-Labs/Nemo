"""End-to-end: the REAL Swift HermesConnection/HermesGateway/HermesRemoteCapabilityBridge (test-only executable
NemoHermesE2EClient) against a disposable loopback server whose socket is served by Hermes' real
``tui_gateway.ws.handle_ws`` -> ``AuthorityConnection`` with ``nemo_remote`` loaded by the real ``PluginManager``.
Auth uses Hermes' real one-shot WS tickets (``dashboard_auth.ws_tickets``). Fakes: the model's reply callback and
the Swift-side calendar executor only. Scratch HERMES_HOME (tmp_path); no live install touched.
Run: PYTHONPATH=<hermes-agent> pytest --import-mode=importlib -c /dev/null verify_swift_e2e.py"""
import asyncio
import json
import os
import secrets
import shutil
from pathlib import Path
from types import SimpleNamespace

import pytest
import hermes_yaml as yaml
from aiohttp import web, ClientSession, WSServerHandshakeError

ROOT = Path(__file__).resolve().parents[2]
CLIENT = ROOT / 'Packages/NemoCore/.build/debug/NemoHermesE2EClient'
PROTO = 'hermes-gateway-v1'


async def _authority(tmp_path, monkeypatch, answer):
    # Same construction as tests.gateway.test_surface_admission._authority, but the profile id is the scratch
    # home so the client's real ``profile`` param resolves to this authority (as a served profile does).
    from gateway.config import GatewayConfig, Platform
    from gateway.session import SessionSource, SessionStore
    from gateway.session_authority import LiveSession, initialize_session_authority
    from tests.fixtures.storage_seed import seed_session
    monkeypatch.setenv('HERMES_HOME', str(tmp_path))
    # A scratch home nested under ~/.hermes is otherwise resolved to the real root.
    # Point profile discovery at the disposable home, without bypassing authorization.
    from hermes_cli import profiles
    monkeypatch.setattr(profiles, '_get_default_hermes_home', lambda: tmp_path)
    store = SessionStore(tmp_path / 'sessions', GatewayConfig())
    runner = SimpleNamespace(_session_db=store.persistence, session_store=store, _draining=False,
                             _handle_message=answer, _adapter_for_source=lambda source: None)
    authority = await initialize_session_authority(runner, profile_id=str(tmp_path), instance_id='owner')
    seed_session(authority.persistence, 's', 'telegram')
    authority.sessions['s'] = LiveSession(SessionSource(platform=Platform.TELEGRAM, chat_id='c'), 's')
    authority.sessions['private'] = LiveSession(
        SessionSource(platform=Platform.LOCAL, chat_id='private', user_id='different-user'), 'private')
    runner.session_authority = authority
    return authority, runner


class _WS:
    """Starlette-shaped adapter over an aiohttp socket: exactly the surface ``handle_ws`` uses."""
    def __init__(self, request, authority):
        self._request, self.scope = request, {'hermes.session_authority': authority}
        self.client = SimpleNamespace(host='127.0.0.1', port=None)
        self.app = SimpleNamespace(state=SimpleNamespace(session_authority=authority))
        self._ws = None
    async def accept(self, subprotocol=None):
        self._ws = web.WebSocketResponse(protocols=(subprotocol,) if subprotocol else (), max_msg_size=16 << 20)
        await self._ws.prepare(self._request)
    async def receive_text(self):
        msg = await self._ws.receive()
        if msg.type.name == 'TEXT':
            return msg.data
        raise ConnectionError(f'ws closed: {msg.type.name}')
    async def send_text(self, text):
        if '"error"' in text:
            print('AUTHORITY_REPLY', text, flush=True)
        await self._ws.send_str(text)
    async def close(self, code=1000):
        await self._ws.close(code=code)


def _app(authority, passwords):
    from hermes_cli.dashboard_auth import ws_tickets
    from tui_gateway.ws import handle_ws
    cookies = {}  # cookie -> account

    def authed(request):
        return cookies.get(request.cookies.get('hermes_session', ''))

    async def status(request):
        return web.json_response({'version': '0.99.0', 'auth_required': True, 'auth_providers': ['basic'],
                                  'install_id': 'e2e-install'})
    async def login(request):
        body = await request.json()
        user = body.get('username')
        if body.get('provider') != 'basic' or user not in passwords or body.get('password') != passwords[user]:
            return web.json_response({'error': 'invalid'}, status=401)
        cookie = secrets.token_urlsafe(16)
        cookies[cookie] = user
        resp = web.json_response({'ok': True})
        resp.set_cookie('hermes_session', cookie, httponly=True)
        return resp
    async def me(request):
        return web.json_response({'provider': 'basic', 'user_id': authed(request)}) if authed(request) else web.Response(status=401)
    async def ticket(request):
        if not authed(request):
            return web.Response(status=401)
        return web.json_response({'ticket': ws_tickets.mint_ticket(user_id=authed(request), provider='basic')})
    async def ws(request):
        offered = [p.strip() for p in request.headers.get('Sec-WebSocket-Protocol', '').split(',')]
        tickets = [p[len('hermes-gateway-ticket.'):] for p in offered if p.startswith('hermes-gateway-ticket.')]
        if PROTO not in offered or len(tickets) != 1:
            return web.Response(status=401)
        try:
            info = ws_tickets.consume_ticket(tickets[0])
        except Exception:
            return web.Response(status=401)
        identity = {'user_id': info['user_id'], 'provider': info['provider'], 'profile_scope': 'host'}
        sock = _WS(request, authority)
        # The dashboard gate (chat_ws.py) makes its verified owner an operator; a second account is not
        # (as a native grant without the operator flag, run_api.py).
        await handle_ws(sock, auth_identity=identity, operator=info['user_id'] == 'owner', subprotocol=PROTO)
        return sock._ws
    app = web.Application()
    app.add_routes([web.get('/api/status', status), web.post('/auth/password-login', login),
                    web.get('/api/auth/me', me), web.post('/api/auth/ws-ticket', ticket),
                    web.get('/api/ws', ws)])
    return app


async def _line(proc, want, seen, timeout=30):
    while True:
        raw = await asyncio.wait_for(proc.stdout.readline(), timeout)
        assert raw, f'client exited before {want!r}; saw {seen}'
        line = raw.decode().strip()
        seen.append(line)
        if line.startswith(want):
            return line
        assert not line.startswith(('FAILED', 'UNEXPECTED')), seen


@pytest.mark.asyncio
async def test_swift_client_roundtrip_through_real_authority(tmp_path, monkeypatch):
    assert CLIENT.exists(), 'swift build --package-path Packages/NemoCore --product NemoHermesE2EClient'
    from hermes_cli import plugins
    from gateway import run_api
    from tools.registry import registry

    async def answer(event):  # fake model reply; never reached by this test's RPCs
        return 'ok'
    authority, runner = await _authority(tmp_path, monkeypatch, answer)
    monkeypatch.setattr(run_api, '_ACTIVE_RUNNER', runner)
    shutil.copytree(Path(__file__).parent / 'nemo_remote', tmp_path / 'plugins' / 'nemo_remote',
                    ignore=shutil.ignore_patterns('__pycache__'))
    (tmp_path / 'config.yaml').write_text(yaml.safe_dump({'plugins': {'enabled': ['nemo_remote']}}))
    manager = plugins.PluginManager()
    monkeypatch.setattr(plugins, '_plugin_manager', manager)
    manager.discover_and_load() if hasattr(manager, 'discover_and_load') else None

    password, guest_password = secrets.token_urlsafe(12), secrets.token_urlsafe(12)
    runner_web = web.AppRunner(_app(authority, {'owner': password, 'guest': guest_password}))
    await runner_web.setup()
    site = web.TCPSite(runner_web, '127.0.0.1', 0)
    await site.start()
    port = site._server.sockets[0].getsockname()[1]
    base = f'http://127.0.0.1:{port}'
    env = {**os.environ, 'E2E_PROFILE': 'default'}
    seen = []
    proc = await asyncio.create_subprocess_exec(str(CLIENT), base, password, stdin=asyncio.subprocess.PIPE,
                                                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT, env=env)
    try:
        # Unauthenticated / forged upgrades never reach the authority.
        async with ClientSession() as http:
            for headers in ({'Sec-WebSocket-Protocol': PROTO}, {'Sec-WebSocket-Protocol': f'{PROTO}, hermes-gateway-ticket.forged'}):
                with pytest.raises(WSServerHandshakeError) as refused:
                    await http.ws_connect(f'{base}/api/ws', headers=headers)
                assert refused.value.status == 401

        await _line(proc, 'CONNECTED', seen)
        await _line(proc, 'RESUMED', seen)
        registered = await _line(proc, 'REGISTERED', seen)
        assert 'state=registered' in registered, seen

        entry = registry.get_entry('nemo_device')
        assert entry is not None, 'nemo_device tool not registered by PluginManager'
        call = lambda **a: json.loads(entry.handler(a, session_id='s', task_id='run-e2e'))
        listed = await asyncio.to_thread(call, action='list')
        assert [d['device_id'] for d in listed['devices']] == ['device000'], listed
        assert (await asyncio.to_thread(lambda: json.loads(entry.handler({'action': 'list'}, session_id='private'))))['devices'] == []

        result = await asyncio.to_thread(call, action='invoke', capability='calendar.upcoming_events',
                                         arguments={'days': 2, 'limit': 3})
        executed = await _line(proc, 'EXECUTED', seen)
        assert 'calendar.upcoming_events' in executed and '"days":2' in executed, executed
        assert result.get('ok') is True, result
        assert result['content']['events'][0]['title'] == 'Fixture standup', result
        assert result['provenance']['trust'] == 'untrusted_external_content', result
        assert result['provenance']['device_id'] == 'device000', result

        proc.stdin.write(b'WITHDRAW\n'); await proc.stdin.drain()
        await _line(proc, 'WITHDRAWN', seen)
        assert (await asyncio.to_thread(call, action='list'))['devices'] == [], 'withdraw did not remove the device'
        gone = await asyncio.to_thread(call, action='invoke', capability='calendar.upcoming_events', arguments={})
        assert gone.get('ok') is False, gone
        await _line(proc, 'DONE', seen)
        assert await asyncio.wait_for(proc.wait(), 15) == 0, seen

        # Unauthorized: a second, non-operator account cannot register into a session it does not own.
        guest = await asyncio.create_subprocess_exec(str(CLIENT), base, guest_password, 'guest',
                                                     stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        gout = (await asyncio.wait_for(guest.communicate(), 30))[0].decode()
        seen.extend(gout.splitlines())
        assert 'CONNECTED' in gout and 'REJECTED permission_denied state=failed("permission_denied")' in gout, gout
        assert (await asyncio.to_thread(lambda: json.loads(entry.handler({'action': 'list'}, session_id='private'))))['devices'] == []

        bad = await asyncio.create_subprocess_exec(str(CLIENT), base, 'wrong-password', 'badpassword',
                                                   stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        out = (await asyncio.wait_for(bad.communicate(), 30))[0].decode()
        assert 'SIGNIN_REJECTED' in out and 'rejected(401)' in out, out
    finally:
        if proc.returncode is None:
            proc.kill(); await proc.wait()
        print('\n'.join(seen))
        await runner_web.cleanup()
        manager.unload('nemo_remote')
