"""Local CodeGraph controls for the terminal panel. Never run project-local shims."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

import graph_clients
import workbench as w
from workbench import require

PACKAGE = 'npm:@colbymchenry/codegraph'
VERSION = '1.6.7'
CONFIG = w.HOME / '.config/mise/conf.d/91-maru-codegraph.toml'
MISE = w.BREW.parent / 'mise'
SHIM = w.HOME / '.local/share/mise/shims/codegraph'


def run(*args, timeout=10):
    env = dict(os.environ, CODEGRAPH_TELEMETRY='0', MISE_AUTO_INSTALL='false', MISE_YES='0')
    result = subprocess.run(args, cwd=w.HOME, env=env, stdin=subprocess.DEVNULL,
                            capture_output=True, text=True, errors='replace', timeout=timeout)
    require(result.returncode == 0, (result.stderr or result.stdout).strip()[-600:] or 'CodeGraph 실행 실패')
    return result.stdout.strip()


def install():
    require(not CONFIG.is_symlink() and not CONFIG.exists(), '기존 mise 설정을 확인하세요.')
    run(MISE, 'install', PACKAGE+'@'+VERSION, timeout=180)
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    # A dedicated drop-in leaves the user's global config and MARU runtime pins intact.
    with CONFIG.open('x') as file:
        file.write(f'[tools]\n"{PACKAGE}" = "{VERSION}"\n')
    try:
        require(run(SHIM, '--version') == VERSION, 'CodeGraph 버전 확인 필요')
    except (OSError, ValueError, subprocess.TimeoutExpired):
        CONFIG.unlink()
        raise
    return 'CodeGraph '+VERSION+' 설치 및 활성화 완료'


def safe_index(folder):
    index = folder/'.codegraph'
    return (not index.is_symlink() and (not index.exists() or
            (index.is_dir() and not any(p.is_symlink() for p in index.iterdir()))))


def status(cli, folder):
    data = json.loads(run(cli, 'status', '--json', folder, timeout=30))
    require(isinstance(data,dict) and data.get('initialized') is True and
            Path(data.get('indexPath') or '').resolve() == folder/'.codegraph' and
            isinstance(data.get('fileCount'),int), '인덱스 상태 확인 필요')
    return data


def summary(data):
    pending = sum((data.get('pendingChanges') or {}).values())
    text = f"파일 {data['fileCount']}개 · 심볼 등 노드 {data.get('nodeCount',0)}개 · 변경 {pending}개"
    if (data.get('index') or {}).get('reindexRecommended') or data.get('worktreeMismatch'):
        text += ' · 재구축 권장'
    return text


def update(cli, folder, command):
    require(safe_index(folder), '인덱스 경로 확인 필요')
    options = ['--local-only','--yes'] if command=='init' else ['--quiet']
    run(cli, command, *options, folder, timeout=600)
    return 'CodeGraph · '+summary(status(cli,folder))


def panel(page):
    cli = shutil.which('codegraph')
    version = ''
    if cli:
        try:
            version = run(cli,'--version')
            require(re.fullmatch(r'v?\d+\.\d+\.\d+[-+.\w]*',version), '버전 확인 필요')
        except (ValueError,OSError,subprocess.TimeoutExpired):
            version = ''
    if not version:
        detail = '실행 불가 · mise 활성화 또는 경로 확인 필요' if cli else '미설치'
        page.row('CodeGraph · 코드 탐색',detail)
        if (not cli or Path(cli)==SHIM) and not CONFIG.exists() and not CONFIG.is_symlink():
            if MISE.is_file() and shutil.which('node'):
                page.action('codegraph-install','설치 및 활성화',
                            f'mise로 {PACKAGE}@{VERSION}을 설치하고 이 Mac의 사용자 설정에 추가합니다.\n{CONFIG}\n프로젝트 인덱스는 별도로 생성합니다.',install,cli)
            else:
                page.row('먼저 준비할 도구','패키지 관리에서 mise, 런타임에서 Node.js를 준비하세요.')
        return
    page.row('CodeGraph · 코드 탐색',f'{version} · {cli}\n파일 전체 대신 관련 심볼과 호출 관계를 찾습니다.')
    graph_clients.panel(page,cli)
    folder = page.folder
    if not folder or not ((folder/'.git').is_dir() or (folder/'.git').is_file()):
        page.row('프로젝트 인덱스','프로젝트 선택에서 Git 저장소 또는 워크트리의 최상위 폴더를 선택하세요.')
        return
    if not safe_index(folder):
        page.row('프로젝트 인덱스','잘못된 경로 또는 심볼릭 링크 · 작업 차단')
        return
    db = folder/'.codegraph/codegraph.db'
    actions = [('init','인덱스 생성')]
    detail = '인덱스 없음'
    if db.is_file():
        try:
            data = status(cli,folder)
        except (ValueError,OSError,subprocess.TimeoutExpired):
            page.row('프로젝트 인덱스','조회 실패 · codegraph status로 인덱스를 확인하세요.')
            return
        if data.get('rebuildInProgress'):
            page.row('프로젝트 인덱스','재구축 중 · 잠시 후 새로고침하세요.')
            return
        detail = summary(data)
        actions = [('index','전체 재구축')]
        if not data.get('worktreeMismatch'):
            actions.insert(0,('sync','변경분 동기화'))
    page.row('프로젝트 인덱스',detail)
    identity = [cli,version,folder.stat().st_ino,db.stat().st_ino if db.is_file() else None]
    for command,label in actions:
        page.action('codegraph-'+command,label,
                    f'{folder}\n{label} · 신뢰하는 저장소의 소스를 읽어 .codegraph/에 로컬로 저장합니다. 원격 분석과 사용 통계 전송은 하지 않습니다.',
                    lambda cmd=command:update(cli,folder,cmd),identity)
