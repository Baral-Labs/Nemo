"""Parent-owned verification using Hermes' real plugin manager and authority dispatcher."""
import asyncio
import json
import shutil
from pathlib import Path
import pytest
import hermes_yaml as yaml
from tests.gateway.test_surface_admission import _authority

@pytest.mark.asyncio
async def test_real_authority_loads_nemo_plugin_and_gates_sessions(tmp_path, monkeypatch):
    from gateway.session_controls import AuthorityConnection
    from hermes_cli import plugins
    from gateway.config import Platform
    from gateway.session_authority import LiveSession
    from gateway.session import SessionSource
    async def answer(event): return 'ok'
    authority = await _authority(tmp_path, monkeypatch, answer)
    src = Path(__file__).parent / 'nemo_remote'
    shutil.copytree(src, tmp_path / 'plugins' / 'nemo_remote', ignore=shutil.ignore_patterns('__pycache__'))
    (tmp_path / 'config.yaml').write_text(yaml.safe_dump({'plugins': {'enabled': ['nemo_remote']}}))
    manager = plugins.PluginManager()
    monkeypatch.setattr(plugins, '_plugin_manager', manager)
    authority.sessions['private'] = LiveSession(SessionSource(platform=Platform.LOCAL, chat_id='private', user_id='different-user'), 'private')
    owner = AuthorityConnection(authority, object(), {'user_id':'owner'})
    reader = AuthorityConnection(authority, object(), {'user_id':'owner','capabilities':['session:read']})
    params={'protocol':'nemo.remote.v1','session_id':'s','device_id':'device000','registration_id':'register00','capabilities':[{'name':'calendar.upcoming_events','read_only':True,'input_schema':{'type':'object'}}]}
    async def call(peer, method, data):
        return await peer.dispatch({'id':1,'method':'plugin.nemo_remote.'+method,'params':data})
    try:
        response=await call(owner,'register',params)
        assert response.get('result',{}).get('ok') is True, response
        denied=await call(reader,'register',params)
        assert denied['error']['data']['reason']=='permission_denied',denied
        denied=await call(owner,'register',{**params,'session_id':'private'})
        assert denied['error']['data']['reason']=='permission_denied',denied
        response=await call(owner,'withdraw',{k:v for k,v in params.items() if k!='capabilities'})
        assert response.get('result',{}).get('withdrawn') is True,response
    finally:
        await owner.close();await reader.close()
        manager.unload('nemo_remote')
