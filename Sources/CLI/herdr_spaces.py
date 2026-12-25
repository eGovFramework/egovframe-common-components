"""Portfolio-backed Herdr workspaces. Only agents started here accept mobile prompts."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import stat
import subprocess
import time
import unicodedata

import portfolio
import space_memory
import session_permissions as permissions
import relay
import workbench as w
from workbench import require

SESSION = 'maru-spaces'
ROOT = w.STATE.parent/'spaces'
KINDS = w.SESSION_TOOLS
READY = ('idle', 'done')
OFFLINE = 'Herdr 전용 세션이 꺼져 있습니다. 프로젝트를 열거나 동기화하세요.'
CHECK = 'Herdr 전용 세션과 설치 상태를 확인하세요.'
DENIED = '기기에서 시작한 개인 프로젝트 에이전트를 다시 선택하세요.'
NOT_READY = '입력 대기 상태가 아닙니다. Mac의 Herdr에서 직접 확인하세요.'
UNCERTAIN = '응답을 확인하지 못했습니다. 중복 전송하지 말고 Mac의 Herdr를 확인하세요.'
PERMISSION_CHANGED = '세션 권한을 확인할 수 없거나 변경되었습니다. 새 에이전트를 시작하세요.'
INVALID_TEXT = '제어 문자 없이 4,000자 이내로 입력하세요.'
QUESTION_ONLY = '명령이나 승인 대신 질문을 입력하세요.'


class PromptError(ValueError):
    def __init__(self,attempted,reason):
        self.delivery = 'uncertain' if attempted else 'not_sent'
        if attempted:
            super().__init__(UNCERTAIN)
        else:
            # Never relay raw filesystem, policy or backend errors to the browser.
            if reason not in (DENIED,NOT_READY,PERMISSION_CHANGED,INVALID_TEXT,QUESTION_ONLY,CHECK):
                reason = 'Mac에서 Herdr 연결과 프로젝트 권한을 확인한 뒤 새로고침하세요.'
            super().__init__('전송하지 않았습니다. '+reason)


def _projects(cfg=None):
    rows = portfolio.inventory(portfolio.GROUPS)['projects']
    projects = {}
    roots = {}
    if cfg is None:
        cfg = permissions.load()
    for row in rows:
        path = row['path']
        key = portfolio.path_key(path)
        uid = hashlib.sha256(os.fsencode(key)).hexdigest()
        projects[uid] = dict(id=uid, name=row['name'], group=row['group'], path=path,
                             personalAllowed=row['group']=='personal' and row.get('storageGroup','personal')=='personal',
                             permission=permissions.LABELS[permissions.effective(path,cfg)],
                             predictions=permissions.predictions_enabled(cfg),
                             space='', running=0, working=0, agents=[], spaceAgents=[])
        roots[key] = projects[uid]
    # An explicitly registered checkout wins over another repository's worktree list.
    for row in rows:
        for tree in row['worktrees']:
            if not tree['prunable']:
                roots.setdefault(portfolio.path_key(tree['path']), roots[portfolio.path_key(row['path'])])
    return projects, roots


def _project(projects, uid, personal=True):
    require(isinstance(uid, str) and uid in projects, '프로젝트 목록을 새로고침하세요.')
    row = projects[uid]
    root = Path(row['path'])
    require((not personal or row['personalAllowed']) and root.is_dir() and root.resolve()==root
            and root not in (w.HOME, Path('/')) and str(root).isprintable(), '프로젝트 경로와 분류를 확인하세요.')
    return row


def personal_path(project_id):
    return _project(_projects()[0], project_id)['path']


def _env():
    # Never let an inherited caller pane, socket, remote, or provider key retarget a launch.
    return {k:v for k,v in os.environ.items() if k in ('HOME','PATH','USER','LOGNAME','SHELL','TERM',
            'TERM_PROGRAM','COLORTERM','TMPDIR','LANG','SSH_AUTH_SOCK','LC_CTYPE')}


def _run(*args, timeout=6, raw=False):
    try:
        proc = subprocess.run(['herdr', *args], env=_env(), cwd=w.HOME, timeout=timeout,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, errors='replace')
        if raw and not proc.returncode:
            return proc.stdout
        response = json.loads(proc.stderr if proc.returncode else proc.stdout)
        if proc.returncode:
            if response.get('error', {}).get('code')=='agent_not_ready' and args[2:4]==('agent','start'):
                # Trust/login dialogs retain the name. Never send a key to dismiss one.
                return _api('agent','get',args[4])
            raise ValueError(CHECK)
        return response
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
        raise ValueError(CHECK) from None


def _api(*args, **options):
    return _run('--session',SESSION,*args,**options)['result']


def _snapshot():
    return _api('api','snapshot')['snapshot']


def _sessions():
    return {s['name']:s['socket_path'] for s in _run('session','list','--json')['sessions'] if s['running']}


def _ensure():
    if SESSION in _sessions():
        return _snapshot()
    try:
        binary = shutil.which('herdr')
        require(binary,CHECK)
        server = subprocess.Popen([binary,'--session',SESSION,'server'], cwd=w.HOME, env=dict(_env(),PATH=w.herdr_path()),
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        raise ValueError(CHECK) from None
    deadline = time.monotonic()+6
    while time.monotonic()<deadline and server.poll() is None:
        try:
            return _snapshot()
        except ValueError:
            time.sleep(0.1)
    raise ValueError(CHECK)


def _spaces(snapshot, projects):
    spaces = {}
    assigned = set()
    for space in snapshot['workspaces']:
        uid = space.get('tokens',{}).get('maru_project')
        if uid:
            assigned.add(space['workspace_id'])
            spaces.setdefault(uid,space['workspace_id'])
    # Also reuse existing, untagged workspaces, but never on label alone.
    by_path = {portfolio.path_key(p['path']):p['id'] for p in projects.values()}
    for pane in snapshot['panes']:
        uid = by_path.get(portfolio.path_key(pane.get('cwd')))
        wid = pane['workspace_id']
        if uid and wid not in assigned and uid not in spaces:
            spaces[uid] = wid
            assigned.add(wid)
    return spaces


def _receipt(agent, row):
    name = agent.get('name')
    if not row['personalAllowed'] or not name or not re.fullmatch('maru-[0-9a-f]{24}',name):
        return None
    try:
        record = relay.read(ROOT/(name+'.json'))
        info = Path(row['path']).stat()
    except (ValueError,OSError):
        return None
    if (record['project']==row['id'] and record['identity']==[info.st_dev,info.st_ino]
            and record['terminal']==agent['terminal_id'] and record['kind'] in KINDS
            and _kind(agent)==record['kind'] and _cwd(agent)==portfolio.path_key(row['path'])):
        return record
    return None


def _kind(agent):
    name = (agent.get('agent') or '').lower()
    return {'claude code':'claude','oh my pi':'omp','oh-my-pi':'omp','github copilot':'copilot',
            'antigravity':'agy','muse code':'muse'}.get(name,name)


def _cwd(agent):
    return portfolio.path_key(agent.get('foreground_cwd') or agent.get('cwd') or '')


def _count(agents, roots, dedicated):
    seen = set()
    for agent in agents:
        terminal = agent['terminal_id']
        if terminal in seen or not agent.get('agent'):
            continue
        seen.add(terminal)
        path = Path(_cwd(agent))
        while path.is_absolute() and str(path) not in roots and path!=path.parent:
            path = path.parent
        row = roots.get(str(path))
        if not row:
            continue
        row['running'] += 1
        state = agent['agent_status']
        row['working'] += int(state=='working')
        if dedicated and row['space']==agent['workspace_id']:
            record = _receipt(agent,row)
            if record and record['kind']=='omp' and state in READY and _channel(record['pid']).is_dir():
                state = 'working'
                row['working'] += 1
            # The desktop roster is read-only. Chat still requires a matching launch receipt.
            entry = dict(id=str(terminal),name=agent.get('name') or str(terminal),kind=_kind(agent),state=state)
            row['spaceAgents'].append(entry)
            if record:
                if state in READY:
                    try:
                        if _foreground(agent,record['kind'])!=record['pid']:
                            continue
                    except ValueError:
                        continue
                    if agent.get('launch_pending') or not agent.get('interactive_ready',True):
                        state = 'unknown'
                mode = permissions.LABELS.get(record.get('mode'),'이전 세션')
                label = mode+' · '+record['label']+' · '+agent['name'][-4:]
                entry.update(name=label,state=state)
                if mode == row['permission']:
                    row['agents'].append(dict(id=agent['name'],name=label,state=state,kind=record['kind']))


def _inventory(projects, roots, message=''):
    online = False
    partial = False
    try:
        sessions = _sessions()
        if SESSION in sessions:
            snapshot = _snapshot()
            online = True
            for uid,wid in _spaces(snapshot,projects).items():
                if uid in projects:
                    projects[uid]['space'] = wid
            _count(snapshot['agents'], roots, True)
        for name in sessions:
            if name==SESSION:
                continue
            try:
                result = _run('--session',name,'agent','list',timeout=2)['result']
                _count(result['agents'],roots,False)
            except ValueError:
                partial = True
    except ValueError:
        message = CHECK
    if not message:
        message = 'Herdr 전용 세션 연결됨' if online else OFFLINE
    if partial:
        message += ' · 다른 세션 일부는 집계하지 못했습니다.'
    return dict(projects=list(projects.values()),online=online,message=message)


def inventory():
    return _inventory(*_projects())


def _lock():
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(ROOT.resolve()==ROOT and ROOT.stat().st_uid==os.getuid(),'작업공간 설정 경로를 확인하세요.')
    return relay.lock(ROOT/'spaces.lock',True)


def _create(row):
    label = portfolio.GROUPS[row['group']]+' · '+row['name']
    result = _api('workspace','create','--cwd',row['path'],'--label',label,
                  '--env','PATH='+w.herdr_path(),'--no-focus')
    wid = result['workspace']['workspace_id']
    _run('--session',SESSION,'workspace','report-metadata',wid,'--source','maru',
         '--token','maru_project='+row['id'],raw=True)
    return result['root_pane']


def sync():
    projects,roots = _projects()
    made = skipped = 0
    with _lock():
        existing = _spaces(_ensure(),projects)
        # Each workspace owns a PTY. Only explicit sync creates all; allocate serially,
        # stop on resource errors and leave existing workspaces and user tabs alone.
        for uid in projects:
            if uid in existing:
                continue
            try:
                row = _project(projects,uid,False)
            except ValueError:
                skipped += 1
                continue
            try:
                _create(row)
            except ValueError:
                return _inventory(projects,roots,f'{made}개 추가 후 중단 · 프로젝트 경로와 Herdr 자원을 확인하세요.')
            made += 1
    message = f'작업공간 {made}개 추가 · 기존 연결 유지'
    if skipped:
        message += f' · 경로 확인 필요 {skipped}개'
    return _inventory(projects,roots,message)


def focus(project_id):
    projects,roots = _projects()
    row = _project(projects,project_id,False)
    with _lock():
        snapshot = _ensure()
        wid = _spaces(snapshot,projects).get(project_id)
        created = None
        if not wid:
            created = _create(row)
            wid = created['workspace_id']
        _api('workspace','focus',wid)

        def invoke(*args,raw=False):
            if raw:
                return _run('--session',SESSION,*args,raw=True)
            return _api(*args)

        w.herdr_shell(invoke,row['path'],wid,snapshot['panes'],w.herdr_path(),created)
    return _inventory(projects,roots,row['name']+' 작업공간 선택됨')


def _omp_model(predictions):
    import lab_inference, relay_usage
    cfg = relay.settings()
    if cfg['enabled']:
        require(cfg['mode']!='manual','Herdr에서는 수동 지정 모델을 자동으로 사용하지 않습니다. 협업에서 자동 선택 또는 로컬 모드를 선택하세요.')
        snap = relay.snapshot(relay.Journal(relay.ROOT/'sessions.sqlite3'),cfg)[0]
    else:
        # No managed policy: consider verified subscriptions and registered local Qwen only.
        cfg = dict(relay.policy.defaults(),providers=list(relay.policy.PROVIDERS))
        snap = relay_usage.snapshot()
    choices = relay.routes(cfg,snap)
    require(choices['lead'],'사용 가능한 OMP 구독 모델이나 로컬 Qwen을 확인하세요.')
    model = choices['lead'][0]['model']
    require(relay_usage.provider_id(model)==choices['lead'][0]['id'],'허용된 OMP 모델을 확인하세요.')
    lab_inference.target(model)
    return model,relay.overlay(cfg,choices,model,[model],predictions=predictions)


def _arguments(kind,mode,predictions):
    require(kind in KINDS and shutil.which(kind,path=w.herdr_path()),'지원하는 에이전트와 설치 상태를 확인하세요.')
    flags = permissions.arguments(kind,mode,managed=True)
    if kind!='omp':
        return {'codex':'Codex','claude':'Claude Code','copilot':'GitHub Copilot',
                'agy':'Antigravity','muse':'Muse Code'}[kind],flags
    model,overlay = _omp_model(predictions)
    overlay['tools'] = dict(approvalMode=permissions.OMP[mode])
    key = f"{model}:{mode}:{overlay['composer']['predictions']}"
    config = ROOT/('omp-'+hashlib.sha256(key.encode()).hexdigest()+'.yml')
    relay.store(config,overlay)
    return 'OMP · '+model, ['--offline','--model',model,'--config',str(config),*flags,
            '--no-session','--no-skills','--no-extensions','--no-judge','--no-spotlight',
            '--trusted-extension',str(relay.BASE/'space_reply.ts'),'--no-lsp','--only-mcp','maru-none',
            '--no-context-files','--no-rules','--no-title']


def _foreground(agent,kind):
    # Herdr retains the name of a suspended agent. Never target its foreground shell.
    info = _api('pane','process-info','--pane',agent['pane_id'])['process_info']
    pid = info.get('foreground_process_group_id')
    require(pid and pid!=info.get('shell_pid'),NOT_READY)
    for proc in info.get('foreground_processes',[]):
        if proc['pid']!=pid:
            continue
        argv = proc.get('argv') or []
        executable = Path(proc['name']).name.lower()
        if executable==kind or (executable in ('node','bun') and any(
                kind in Path(arg).parts or Path(arg).stem==kind for arg in argv[:2])):
            return pid
    raise ValueError(NOT_READY)


def start(project_id,kind,expected=None,predictions=None,*,focus_agent=False):
    relay.personal()
    changed = '세션 권한 또는 다음 요청 추천 설정이 변경되었습니다. 새로고침 후 다시 시작하세요.'
    with _lock():
        cfg = permissions.load()
        projects,roots = _projects(cfg)
        row = _project(projects,project_id)
        mode = permissions.effective(row['path'],cfg)
        # Foundation can decompose Hangul in Process arguments.
        if expected is not None or predictions is not None:
            require(isinstance(expected,str) and unicodedata.normalize('NFC',expected)==row['permission']
                    and predictions is row['predictions'],changed)
        label,args = _arguments(kind,mode,row['predictions'])
        snapshot = _ensure()
        wid = _spaces(snapshot,projects).get(project_id)
        if wid:
            pane = _api('tab','create','--workspace',wid,'--cwd',row['path'],'--label',kind,
                        '--env','PATH='+w.herdr_path(),'--no-focus')['root_pane']
        else:
            pane = _create(row)
        name = 'maru-'+secrets.token_hex(12)
        info = Path(row['path']).stat()
        # Model discovery and workspace creation may outlive the confirmation.
        with permissions.preference_lock():
            current = permissions.load()
            require(permissions.effective(row['path'],current)==mode and
                    permissions.predictions_enabled(current)==row['predictions'],changed)
            agent = _api('agent','start',name,'--kind',kind,'--pane',pane['pane_id'],'--',*args,timeout=36)['agent']
        require(agent.get('name')==name and agent['terminal_id']==pane['terminal_id'] and _kind(agent)==kind
                and _cwd(agent)==portfolio.path_key(row['path']),DENIED)
        record = dict(project=project_id, identity=[info.st_dev,info.st_ino],terminal=agent['terminal_id'],
                      pid=_foreground(agent,kind),kind=kind,label=label,mode=mode)
        relay.store(ROOT/(name+'.json'),record)
        if focus_agent:
            _api('agent','focus',name)
    return _inventory(projects,roots,label+' · Mac에서 로그인 및 승인 상태를 확인하세요.')


def _question(text):
    require(isinstance(text,str) and 0<len(text)<=4000 and all(c=='\n' or c.isprintable() for c in text),
            INVALID_TEXT)
    # One submission only, even when the application has disabled bracketed paste.
    lines = [s.strip() for s in text.split('\n') if s.strip()]
    approval = r'y(es)?|n(o)?|ok|allow( once| always)?|approve|always( allow)?|[0-9]+|승인|허용|예|아니오|확인'
    require(lines and all(not unicodedata.normalize('NFKC',s).startswith(('/','!','-','>')) for s in lines)
            and not re.fullmatch(approval,unicodedata.normalize('NFKC',lines[0]),re.I),
            QUESTION_ONLY)
    return ' '.join(lines)


def _live(row,name):
    agent = _api('agent','get',name)['agent']
    record = _receipt(agent,row)
    require(record and agent.get('name')==name and row['space']==agent['workspace_id'],DENIED)
    require(agent['agent_status'] in READY and not agent.get('launch_pending') and
            agent.get('interactive_ready',True) and _foreground(agent,record['kind'])==record['pid'],NOT_READY)
    return agent


def _read(name):
    # Unlike agent get, the CLI's agent read emits plain text, not a JSON envelope.
    return _run('--session',SESSION,'agent','read',name,'--source','recent-unwrapped','--lines','120',raw=True)


def _authorized_receipt(agent,row):
    record = _receipt(agent,row)
    require(record and record.get('mode')==permissions.effective(row['path']),
            PERMISSION_CHANGED)
    return record


class _Dispatch:
    attempted = False
    token = None
    memory_failed = False

    def submit(self,row,name,text):
        # Keep user text out of process listings. Use Herdr's typed agent API, never pane input.
        path = _sessions().get(SESSION)
        require(path,DENIED)
        info = os.lstat(path)
        require(stat.S_ISSOCK(info.st_mode) and info.st_uid==os.getuid(),DENIED)
        params = dict(target=name,text=text)
        if _kind(_live(row,name))!='omp':
            params['wait'] = dict(timeout_ms=120000)
        request = dict(id='maru',method='agent.prompt',params=params)
        payload = json.dumps(request,ensure_ascii=False).encode()+b'\n'
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as sock:
            sock.settimeout(126)
            sock.connect(path)
            agent = _live(row,name)
            written = False
            try:
                # Serialize only the final policy check and write, never storage or the response wait.
                with permissions.preference_lock():
                    _authorized_receipt(agent,row)
                    self.attempted = True
                    sock.sendall(payload)
                    written = True
            finally:
                # sendall can fail after writing bytes. Keep a checkpoint even then.
                if self.attempted:
                    try:
                        self.token = space_memory.begin(row['path'],name,text,learn=written)
                    except (OSError,ValueError):
                        self.memory_failed = True
            with sock.makefile('rb') as stream:
                reply = json.loads(stream.readline(1024*1024))
        require(isinstance(reply,dict) and reply.get('id')=='maru' and 'result' in reply,UNCERTAIN)


def _channel(pid):
    return Path('/private/tmp')/f'maru-omp-{int(pid)}'


def _omp_reply(row,name,question,pid,dispatch):
    # The socket path is short enough for macOS even with a long home directory.
    directory = _channel(pid)
    path = directory/hashlib.sha256(unicodedata.normalize('NFC',question).encode()).hexdigest()[:32]
    directory.mkdir(mode=0o700)
    try:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as listener:
            listener.bind(str(path))
            listener.listen(1)
            listener.settimeout(2)
            dispatch.submit(row,name,question)
            deadline = time.monotonic()+120
            while time.monotonic()<deadline:
                try:
                    conn,_ = listener.accept()
                except socket.timeout:
                    agent = _api('agent','get',name)['agent']
                    require(_receipt(agent,row) and _foreground(agent,'omp')==pid,UNCERTAIN)
                    if agent['agent_status']=='blocked':
                        return dict(text=NOT_READY,state='blocked')
                    continue
                with conn:
                    conn.settimeout(3)
                    with conn.makefile('rb') as stream:
                        reply = json.loads(stream.read(128*1024))
                        text = reply.get('text') if isinstance(reply,dict) else None
                require(isinstance(text,str) and text and len(text)<=16000,UNCERTAIN)
                agent = _api('agent','get',name)['agent']
                require(_receipt(agent,row) and _foreground(agent,'omp')==pid,UNCERTAIN)
                return dict(text=text,state=agent['agent_status'])
            raise ValueError(UNCERTAIN)
    finally:
        path.unlink(missing_ok=True)
        directory.rmdir()


def _reply(before,after,question):
    lines = after.splitlines()
    for index in range(len(lines)-1,-1,-1):
        if lines[index].strip().lstrip('>❯›●• ').strip()==question:
            lines = lines[index+1:]
            break
    else:
        # A scrolling or redrawn TUI may not preserve a common screen prefix.
        old = set(before.splitlines())
        lines = [line for line in lines if not line or line not in old]
    text = '\n'.join(lines).strip()
    require(text,UNCERTAIN)
    return text[-16000:]


def prompt(project_id,agent_id,text):
    dispatch = _Dispatch()
    try:
        return _prompt(project_id,agent_id,text,dispatch)
    except (ValueError,OSError,RuntimeError,subprocess.SubprocessError,KeyError,TypeError) as error:
        raise PromptError(dispatch.attempted,str(error)) from None


def _prompt(project_id,agent_id,text,dispatch):
    question = _question(text)
    require(isinstance(agent_id,str) and re.fullmatch('maru-[0-9a-f]{24}',agent_id),DENIED)
    projects,_ = _projects()
    row = _project(projects,project_id)
    relay.personal()
    require(ROOT.is_dir() and ROOT.resolve()==ROOT,DENIED)
    with relay.lock(ROOT/(agent_id+'.lock')):
        row['space'] = _spaces(_snapshot(),projects).get(project_id)
        agent = _live(row,agent_id)
        record = _authorized_receipt(agent,row)
        if _kind(agent)=='omp':
            result = _omp_reply(row,agent_id,question,record['pid'],dispatch)
        else:
            before = _read(agent_id)
            dispatch.submit(row,agent_id,question)
            if _api('agent','get',agent_id)['agent']['agent_status']=='blocked':
                result = dict(text=NOT_READY,state='blocked')
            else:
                agent = _live(row,agent_id)
                result = dict(text=_reply(before,_read(agent_id),question),state=agent['agent_status'])
        try:
            space_memory.complete(row['path'],agent_id,dispatch.token,result)
        except (OSError,ValueError):
            dispatch.memory_failed = True
        if dispatch.memory_failed:
            result['text'] += '\n\n작업 기억 갱신 실패 · 요청은 이미 전달되었습니다.'
        return result
