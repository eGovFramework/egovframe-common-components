"""Register CodeGraph for new user sessions without replacing custom servers."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import workbench as w
from runtime import unique_object
from workbench import require

ARGS = ['serve','--mcp','--no-telemetry']
DESKTOP = Path('Library/Application Support/Claude/claude_desktop_config.json')


def clients():
    home = w.HOME
    if shutil.which('omp'):
        yield 'OMP',home/'.omp/agent/mcp.json'
        for path in sorted((home/'.omp/profiles').glob('*/agent')):
            if path.is_dir() and not path.is_symlink() and not path.parent.is_symlink():
                yield 'OMP · '+path.parent.name,path/'mcp.json'
    if shutil.which('claude'):
        yield 'Claude Code',home/'.claude.json'
    if shutil.which('codex'):
        yield 'Codex',home/'.codex/config.toml'
    if any((base/'Claude.app').is_dir() for base in (Path('/Applications'),home/'Applications')):
        yield 'Claude Desktop',home/DESKTOP


def call(*args, payload=None):
    proc = subprocess.run(args, cwd=w.HOME, input=payload, stdin=subprocess.DEVNULL if payload is None else None,
                          capture_output=True, text=True, timeout=20)
    require(proc.returncode==0,'클라이언트 실행 실패 · 설치 및 설정을 확인하세요.')
    return proc.stdout


def config(path):
    require(not path.is_symlink() and path.resolve()==path,'연결된 설정 경로는 직접 관리하세요.')
    if not path.exists():
        return {}
    require(path.is_file() and path.stat().st_size<=16*1024*1024,'설정 파일 확인 필요')
    data = json.loads(path.read_text(),object_pairs_hook=unique_object)
    require(isinstance(data,dict) and isinstance(data.get('mcpServers',{}),dict),'MCP 설정 형식 확인 필요')
    return data


def registration(name,path,cli):
    if name=='Codex':
        rows = json.loads(call('codex','mcp','list','--json'))
        servers = {row['name']:row for row in rows}
    else:
        servers = config(path).get('mcpServers',{})
        if name.startswith('OMP') and 'codegraph' not in servers:
            servers = config(path.with_name('.mcp.json')).get('mcpServers',{})
    if 'codegraph' not in servers:
        return '미등록'
    entry = servers['codegraph']
    if not isinstance(entry,dict):
        return '기존 설정 확인 필요'
    if entry.get('disabled') or entry.get('enabled') is False:
        return '사용자 설정에서 꺼짐'
    transport = entry.get('transport',entry)
    if isinstance(transport,dict) and transport.get('command')==cli and transport.get('args')==ARGS:
        return '등록됨'
    return '기존 사용자 설정 유지'


def register(name,path,cli):
    require(registration(name,path,cli)=='미등록','이미 등록된 설정은 변경하지 않습니다.')
    if name=='Codex':
        call('codex','mcp','add','codegraph','--',cli,*ARGS)
    elif name=='Claude Code':
        call('claude','mcp','add','--scope','user','--transport','stdio','codegraph','--',cli,*ARGS)
    else:
        original = w.fingerprint(path) if path.exists() else None
        data = config(path)
        servers = data.setdefault('mcpServers',{})
        require('codegraph' not in servers,'기존 설정 보호')
        servers['codegraph'] = dict(command=cli,args=ARGS)
        path.parent.mkdir(parents=True,exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=path.parent,mode='w',delete=False) as tmp:
            stage = Path(tmp.name)
        try:
            stage.write_text(json.dumps(data,ensure_ascii=False,indent=2)+'\n')
            if original is None:
                os.link(stage,path)
            else:
                require(not path.is_symlink() and original==w.fingerprint(path),'설정 변경 감지 · 다시 확인하세요.')
                os.replace(stage,path)
        finally:
            stage.unlink(missing_ok=True)
    require(registration(name,path,cli)=='등록됨',name+' 등록 확인 필요')


def connect(targets,cli):
    for name,path in targets:
        register(name,path,cli)
    return '등록 완료 · '+', '.join(name for name,_ in targets)+' · 새 세션을 열고 데스크톱 앱은 완전히 종료 후 다시 실행하세요.'


def probe(cli):
    messages = [dict(id=1,method='initialize',params=dict(protocolVersion='2025-06-18',capabilities={},
                     clientInfo=dict(name='MARU',version='1'))),
                dict(method='notifications/initialized'),dict(id=2,method='tools/list',params={})]
    payload = ''.join(json.dumps(dict(jsonrpc='2.0',**msg))+'\n' for msg in messages)
    output = call(cli,*ARGS,payload=payload)
    replies = [json.loads(line) for line in output.splitlines() if line.strip()]
    require(any(r.get('id')==1 and 'result' in r for r in replies) and
            any(t.get('name')=='codegraph_explore' for r in replies if r.get('id')==2
                for t in r.get('result',{}).get('tools',[])), 'CodeGraph MCP 응답 확인 실패')
    return 'MCP 서버 응답 확인 · codegraph_explore 사용 가능. 개별 앱의 연결 여부는 해당 세션에서 확인하세요.'


def panel(page,cli):
    rows,missing = [],[]
    for name,path in clients():
        try:
            state = registration(name,path,cli)
        except (OSError,ValueError,KeyError,TypeError,subprocess.TimeoutExpired):
            state = '설정 확인 필요'
        rows.append(name+' · '+state)
        if state=='미등록':
            missing.append((name,path))
    page.row('CodeGraph · 에이전트 자동 연결','\n'.join(rows or ['지원하는 에이전트를 찾지 못했습니다.'])+
             '\n사용자 설정 기준 · 새 세션부터 적용됩니다. 프로젝트 신뢰 승인이 필요할 수 있습니다.')
    if missing:
        page.action('codegraph-connect','미등록 앱 연결',
                    '다음 사용자 설정에 CodeGraph를 추가합니다. 이미 등록한 서버는 유지합니다.\n'+
                    '\n'.join(f'{name} · {path}' for name,path in missing)+'\n'+cli+' '+' '.join(ARGS),
                    lambda:connect(missing,cli),w.fingerprint(Path(cli)))
    page.action('codegraph-probe','MCP 응답 확인',cli+' · 로컬 서버의 도구 목록만 확인합니다.',lambda:probe(cli))
