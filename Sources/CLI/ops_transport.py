"""Dispatch only the bundled inventory worker, using existing strict SSH trust."""
import json
from pathlib import Path
import subprocess

import local_ai
import ops_worker
import token_servers
from token_runtime import ROLE_LABELS
from workbench import require

TARGETS = {'mac':'로컬',**ROLE_LABELS}


def command(target):
    require(target in TARGETS,'설치 대상을 확인하세요.')
    if target=='mac':
        return ['/usr/bin/python3','-I','-B','-']
    return token_servers.connection(target)


def network_allowed():
    try:
        local_ai.allowed('http://127.0.0.1:8080/v1')
    except (ValueError,OSError,KeyError,TypeError):
        return False
    return True


def validate(result,ids):
    message = '장비에서 올바른 점검 결과를 받지 못했습니다.'
    require(isinstance(result,dict) and set(result)=={'tools','memory','free','used'},message)
    for key in ('memory','free'):
        require(type(result[key]) is int and 0<=result[key]<2**53,message)
    ports = result['used']
    require(isinstance(ports,list) and all(type(port) is int and 0<port<=65535 for port in ports),message)
    relevant = {ops_worker.PACKAGES[key][2] for key in ids}
    result['used'] = sorted(relevant.intersection(ports))
    tools = result['tools']
    require(isinstance(tools,dict) and set(tools)==set(ids),message)
    for item in tools.values():
        require(isinstance(item,dict) and set(item)=={'state','detail'} and
                item['state'] in ('ready','missing','blocked') and isinstance(item['detail'],str)
                and len(item['detail'])<=360 and item['detail'].isprintable(),message)
    return result


def execute(args,ids,install=False):
    require(ids and len(ids)==len(set(ids)) and set(ids)<=ops_worker.PACKAGES.keys(),'지원하지 않는 도구입니다.')
    if install:
        require(network_allowed(),'설치는 온라인 개발환경 네트워크 프로필에서만 가능합니다.')
    # Nothing from the catalog, including URLs and package names, becomes code.
    entry = '''
import json, sys
try:
    print(json.dumps(run(%s,install=%s)))
except (OSError,ValueError):
    sys.exit(2)
''' % (json.dumps(ids),repr(install))
    source = Path(ops_worker.__file__).read_bytes()+entry.encode()
    hint = ' 일부 패키지가 준비됐을 수 있습니다. 다시 점검하세요.' if install else ''
    try:
        result = subprocess.run(args,input=source,capture_output=True,timeout=50+(310*len(ids) if install else 0))
    except subprocess.TimeoutExpired:
        raise ValueError('장비 응답 시간 초과.'+hint) from None
    require(result.returncode!=255,'SSH 연결 실패 · 계정, 기존 호스트 지문과 개인 네트워크를 확인하세요.'+hint)
    require(result.returncode==0,('설치 실패 · Homebrew·Docker 상태와 설치 권한을 확인하세요.' if install else '장비 점검 실패 · macOS 및 시스템 도구를 확인하세요.')+hint)
    require(len(result.stdout)<=65536,'장비 응답 크기를 확인하세요.')
    try:
        data = json.loads(result.stdout)
    except (ValueError,RecursionError):
        raise ValueError('장비의 점검 응답 형식을 확인하세요.') from None
    return validate(data,ids)
