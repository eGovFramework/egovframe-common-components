"""Project-scoped launches. Never send prompts or read process arguments."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import assistants
import lab_inference
import local_ai
import portfolio
import studio
import workbench as w
from workbench import require

TOOLS = {'herdr':'Herdr', 'omp':'OMP', 'claude':'Claude Code', 'codex':'Codex CLI',
         'copilot':'GitHub Copilot CLI', 'agy':'Antigravity CLI', 'hermes':'Hermes'}
IDE = 'antigravity-ide'
TERMINALS = {'ghostty':'Ghostty', 'terminal':'macOS 터미널'}


def _project_rows():
    rows = {}
    issues = []
    try:
        for group, folder in portfolio.candidates(studio.policy()['projects']):
            if str(folder).isprintable():
                category = portfolio.category(folder,group)
                rows[str(folder)] = dict(path=str(folder),label=portfolio.GROUPS[category]+' · '+folder.name,
                                         managed=category==group=='personal')
    except (OSError, ValueError, KeyError, TypeError) as exc:
        issues.append('프로젝트 경로와 정책 확인 필요 · '+str(exc))
    # The registered task repository can live outside the inventory root.
    try:
        root = w.repo('agents-workbench')
    except (OSError, ValueError):
        pass  # A connected task repository is optional.
    else:
        if root.is_absolute() and root.resolve()==root and str(root).isprintable():
            rows.setdefault(str(root),dict(path=str(root),label='연결됨 · '+root.name,managed=False))
    return rows, '\n'.join(issues)


def projects():
    rows,issue = _project_rows()
    return {path:row['label'] for path,row in rows.items()},issue


def executable(name):
    path = lab_inference.executable() if name=='omp' else shutil.which(name)
    return path if path and Path(path).is_absolute() and Path(path).is_file() else ''


def version(binary):
    if not binary:
        return ''
    # Avoid project configuration, auto-installs and returning arbitrary CLI output.
    try:
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([binary,'--version'],cwd=tmp,stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=4,check=True,
                env=dict(os.environ,MISE_AUTO_INSTALL='false',DISABLE_TELEMETRY='1',DO_NOT_TRACK='1'))
        match = re.search(rb'\b[vV]?(\d+\.\d+(?:\.\d+){0,2}(?:-[A-Za-z0-9.-]+)?)\b', result.stdout[:512])
        return match[1].decode() if match else ''
    except (OSError, subprocess.SubprocessError):
        return ''


def processes():
    try:
        out = subprocess.run(['/bin/ps','-U',str(os.getuid()),'-o','comm='],timeout=3,
            stdin=subprocess.DEVNULL,capture_output=True,check=True,text=True,errors='replace').stdout
        return {Path(line.strip()).name for line in out.splitlines()}
    except (OSError, subprocess.SubprocessError):
        return None


def status(include_models=True):
    paths = {name:executable(name) for name in TOOLS}
    models, model_issue, restriction = [], '', ''
    with ThreadPoolExecutor(max_workers=len(TOOLS)+2) as pool:
        running_task = pool.submit(processes)
        project_task = pool.submit(_project_rows)
        versions = {name:pool.submit(version,path) for name,path in paths.items() if path}
        try:
            local_ai.require_online()
        except (ValueError,OSError) as exc:
            restriction = str(exc) or '개발환경 네트워크 프로필을 확인하세요.'
        else:
            if include_models and paths['omp']:
                models, model_issue = lab_inference.collaboration_catalog(paths['omp'])
        running = running_task.result()
        rows, project_issue = project_task.result()
    tools = [dict(id=name,label=TOOLS[name],path=path,version=versions[name].result() if path else '',
                  running=None if running is None else name in running)
             for name,path in paths.items()]
    app, _, release, binary = assistants.app_info(IDE,include_binary=True)
    # The generic Electron process name cannot identify an IDE instance.
    tools.append(dict(id=IDE,label='Antigravity IDE',path=str(app) if app else '',version=release,
                      running=None if running is None or not binary or binary.name=='Electron' else binary.name in running))
    return dict(projects=list(rows.values()),tools=tools,
                models=models,modelIssue=model_issue,projectIssue=project_issue,restriction=restriction)


def launch(args, token=None):
    require(len(args) in (3,4,5), '도구, 터미널, 프로젝트와 OMP 모델을 확인하세요.')
    name, terminal, path = args[:3]
    require((name==IDE and terminal=='app' or name in TOOLS and terminal in TERMINALS)
            and (name=='omp')==(len(args)>=4), '실행 옵션을 확인하세요.')
    root = Path(path)
    require(root.is_dir() and root.resolve()==root and root not in (w.HOME,Path('/'))
            and any(portfolio.path_key(p)==portfolio.path_key(root) and root.samefile(p) for p in projects()[0]),
            '프로젝트가 변경됐습니다. 목록을 새로고침하세요.')
    if name!='herdr':
        local_ai.require_online()
    info = root.stat()
    state = [info.st_dev, info.st_ino]
    page = studio.Page('agent-hub',root)
    warning = '\n신뢰하는 프로젝트만 여세요. 도구가 프로젝트 설정을 읽거나 외부 서비스에 연결할 수 있습니다. 질문은 자동으로 전달하지 않습니다.'
    if name==IDE:
        import session_permissions as permissions
        require(permissions.effective(root)=='ask','Antigravity IDE는 직접 승인 설정에서만 열 수 있습니다.')
        app, bundle, _, binary = assistants.app_info(IDE,include_binary=True)
        require(app and binary,'Antigravity IDE 설치 상태를 확인하세요.')
        state.extend([bundle,w.fingerprint(app/'Contents/Info.plist'),w.fingerprint(binary)])
        message = f'Antigravity IDE에서 폴더 열기\n{path}\n{app}\nIDE에 저장된 권한과 신뢰 설정이 적용됩니다.'+warning
        def open_project():
            w.run('/usr/bin/open','-a',app,root)
            return 'Antigravity IDE에 프로젝트 열기를 요청했습니다.'
        page.row('Antigravity IDE',path)
        page.action(name,'Antigravity IDE',message,open_project,state)
        return page.execute(name,token)
    binary = executable(name)
    require(binary, TOOLS[name]+' 설치 상태를 확인하세요.')
    state.append(w.fingerprint(Path(binary)))
    selector = None
    message = f'{TOOLS[name]} · {TERMINALS[terminal]}\n{path}\n{binary}'
    if name=='herdr':
        omp = shutil.which('omp',path=w.herdr_path())
        if omp:
            message += f'\n셸에서 omp 사용 가능 · {omp}\nOMP는 자동으로 시작하지 않습니다.'
        else:
            message += '\nOMP가 없어 일반 셸만 엽니다.'
    if name=='omp':
        selector = args[3]
        models, error = lab_inference.catalog(binary)
        model = next((row for row in models if row['id']==selector), None)
        require(model, error or '사용 가능한 OMP 모델을 다시 선택하세요.')
        w.require_collaboration(selector)
        environment = model.get('environment', 'unknown')
        if len(args)==5:
            require(args[4]==environment, '모델 환경이 변경되었습니다. 새로고침 후 모델을 다시 선택하세요.')
        state.extend([lab_inference.target(selector), environment])
        scope = {'local':'이 Mac', 'remote':'원격', 'unknown':'환경 미확인 · 외부 서비스에 연결될 수 있습니다.'}
        message += f'\n모델 · {selector}\n연결 · {scope[environment]}'
        if selector.startswith(('meta/', 'nvidia/')):
            message += '\nAPI 요청마다 과금될 수 있습니다.'
    message += warning
    page.row(TOOLS[name],path)
    mode = None
    if name in w.SESSION_TOOLS:
        import session_permissions as permissions
        mode = permissions.effective(root)
        state.append(permissions.arguments(name,mode))
        message += '\n세션 권한 · '+permissions.LABELS[mode]
        if name=='claude' or (name=='omp' and mode!='read'):
            message += '\n이 Mac의 병렬 활동 목록에 도구·소스 파일명·보고된 사용량을 기록합니다. 대화 원문은 저장하지 않습니다.'
        if name in ('copilot','agy'):
            message += '\nCLI에 저장된 도구 권한과 신뢰 설정이 적용될 수 있습니다. 다른 권한 설정은 OMP를 이용하세요.'
    page.action(name,TOOLS[name],message,lambda:w.launch_terminal(name,terminal,root,binary,selector,permission=mode),state)
    return page.execute(name,token)


def main(args):
    if args==['inventory']:
        # The app shares Studio's display catalog, never this live policy check.
        return status(include_models=False)
    if args==['status']:
        return status()
    if args[:1]==['plan']:
        return launch(args[1:])
    if args[:1]==['apply'] and len(args)>=2:
        with w.package_change():
            return launch(args[2:],args[1])
    raise ValueError('maru agent-hub status | inventory | plan 또는 apply <승인값> 뒤에 <도구> <터미널> <프로젝트> [OMP 모델 [local|remote|unknown]] 또는 antigravity-ide app <프로젝트>')


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
