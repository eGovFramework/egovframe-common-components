"""Session-scoped OMP routing. No credential access or writes to OMP settings."""
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager

BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE))
import model_access
import workbench as w
from workbench import require, require_collaboration
import relay_policy as policy
import session_permissions as permissions
from relay_journal import Journal

ROOT = w.STATE.parent/'relay'
DEFAULTS = w.HOME/'.config/maru-workbench/relay-defaults.json'
ROLES = ('lead', 'worker', 'scout', 'review')
TERMINALS = {
    'ghostty': Path('/Applications/Ghostty.app/Contents/MacOS/ghostty'),
    'terminal': Path('/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal'),
}


def read(path):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 262144,
            '협업 설정 파일 또는 세션을 확인하세요.')
    return json.loads(path.read_text())


def store(path, value):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w') as f:
        json.dump(value, f, ensure_ascii=False, allow_nan=False)
    os.replace(f.name, path)


def settings(*, for_display=False):
    path = ROOT/'settings.json'
    if path.exists() or path.is_symlink():
        saved = read(path)
        if isinstance(saved, dict) and isinstance(saved.get('fees'), dict) and isinstance(saved.get('providers'), list) and isinstance(saved.get('roles'), dict):
            # A legacy subscription grant never authorizes paid API calls.
            saved['fees'].pop('muse', None)
            if 'muse' in saved['providers'] or any(v == 'muse' or str(v).startswith('muse-code/') for v in saved['roles'].values()):
                saved['enabled'] = False
                saved['providers'] = [p for p in saved['providers'] if p != 'muse']
                for role, value in saved['roles'].items():
                    if value == 'muse' or str(value).startswith('muse-code/'):
                        saved['roles'][role] = 'off' if saved.get('mode') == 'manual' else 'auto'
        return policy.validate(saved, for_display=for_display)
    if DEFAULTS.exists():
        shared = read(DEFAULTS)
        if isinstance(shared, dict) and isinstance(shared.get('fees'), dict):
            shared['fees'].pop('muse', None)
        value = policy.validate(shared)
        require(not value['enabled'] and value['providers']==['local'], '공유 기본값은 원격 LLM 전용·비활성 상태여야 합니다.')
        return value
    return policy.defaults()


@contextmanager
def lock(path, wait=False):
    with os.fdopen(os.open(path, os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW, 0o600), 'r+') as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        except BlockingIOError:
            raise ValueError('이미 실행 중인 세션입니다. 터미널에서 먼저 종료하세요.') from None
        yield


def personal():
    import local_ai
    local_ai.require_online()


def rejected_models():
    path = ROOT/'rejected-models.json'
    now = time.time()
    return {s:t for s,t in read(path).items() if now < t <= now+86400} if path.exists() else {}


def available(snap):
    blocked = rejected_models()
    if not blocked:
        return snap
    accounts = []
    unsupported = {policy.copilot_base(m) for m in blocked if m.startswith('github-copilot/')}
    for account in snap['accounts']:
        def excluded(model):
            if account['id'] == 'copilot':
                return policy.copilot_base(model) in unsupported
            return model in blocked or (account['id'] == 'antigravity' and
                                        ('quota:'+policy.agy_family(model) in blocked or 'acp429:'+model in blocked))

        rejected = [m for m in account['models'] if excluded(m)]
        if rejected:
            models = [m for m in account['models'] if m not in rejected]
            account = dict(account,models=models,ready=account['ready'] and bool(models),rejected=rejected)
            if account['id'] == 'antigravity':
                if any('acp429:'+m in blocked for m in rejected):
                    account['acpLimited'] = True
                    account['reason'] = 'Antigravity ACP HTTP 429 · 해당 모델 10분 제외. 자동 전환 시 다른 승인된 제공자를 우선합니다. 구독 잔여량과 별개입니다.'
                windows = [w for w in account['windows'] if w['model'] in models]
                best = max(windows, key=lambda w:w['remaining'], default={})
                account.update(windows=windows,remaining=best.get('remaining'),reset=best.get('reset'),
                               ready=account['ready'] and best.get('remaining',0)>0)
        accounts.append(account)
    return dict(snap,accounts=accounts)


def snapshot(db, cfg, dashboard=False, refresh=False):
    import relay_usage
    local = cfg['mode']=='local' or (not dashboard and cfg['providers']==['local'])
    cache = ROOT/('local.json' if local else 'usage.json')
    with lock(ROOT/'usage.lock', True):
        if not refresh and cache.exists() and 0 <= time.time()-cache.stat().st_mtime < 30:
            snap = read(cache)
            now = time.time()
            if not any(a['id'] == 'muse' or (a['id'] == 'antigravity' and any(
                    w.get('expires',w['reset']) <= now for w in a.get('windows', []))) for a in snap['accounts']):
                return available(snap), db.metrics() if dashboard else None
        snap = relay_usage.snapshot(local_only=local)
        metrics = db.metrics(snap)
        store(cache, snap)
        return available(snap), metrics


def _require_access(selectors):
    permitted = model_access.checker('collaboration')
    require(all(map(permitted,selectors)), '모델 협업 권한이 변경되었습니다. 전송 대상을 다시 확인하세요.')


def scope_for(project, cfg, choices, snap):
    import agent_hub, portfolio, lab_inference, ops
    root = Path(project)
    require(cfg['enabled'], '먼저 협업 및 자동 전환에서 관리형 실행을 켜세요.')
    require(root.is_absolute() and root.is_dir() and root.resolve()==root and root not in (w.HOME, Path('/'))
            and project in agent_hub.projects()[0] and portfolio.personal_project(root),
            '등록된 개인 프로젝트만 지원합니다. 경로와 프로젝트 분류를 확인하세요.')
    if cfg['mode']=='manual':
        policy.require_manual(cfg, choices, snap)
    require(choices['lead'], '예비량을 충족하는 허용 모델이 없습니다. 협업 권한·로그인·원격 추론 서버 연결을 확인하세요.')
    allowed = {item['model']:item['id'] for group in choices.values() for item in group}
    info = root.stat()
    prefs = permissions.load()
    return dict(project=project, identity=[info.st_dev,info.st_ino], policy=ops.digest(cfg),
                permission=permissions.effective(project,prefs),
                predictions=cfg['mode']!='manual' and permissions.predictions_enabled(prefs),
                allowed=allowed, targets={model:lab_inference.target(model) for model in allowed})


def launch(db, cfg, project, terminal, token=None, resume=None, *, sprint_project=None, timeline=True):
    import agent_hub, studio
    require(isinstance(terminal,str) and terminal in TERMINALS,'실행 터미널을 선택하세요.')
    binary = TERMINALS[terminal]
    label = agent_hub.TERMINALS[terminal]
    require(binary.is_file() and os.access(binary,os.X_OK),label+' 설치 상태를 확인하거나 다른 터미널을 선택하세요.')
    omp = agent_hub.executable('omp')
    require(omp and os.access(omp,os.X_OK),'OMP 설치 상태를 확인하세요.')
    personal()
    sprint = sprint_project is not None
    if sprint:
        require(project == sprint_project, '체크포인트 프로젝트가 다릅니다.')
    snap, _ = snapshot(db,cfg,refresh=sprint or (cfg['mode']=='manual' and 'local' in cfg['providers']))
    choices = policy.routes(cfg, snap)
    scope = scope_for(project,cfg,choices,snap)
    scope['omp'] = omp
    require(type(timeline) is bool,'실행 기록 설정을 확인하세요.')
    scope['timeline'] = timeline
    lead = choices['lead'][0]
    if resume:
        old = read(ROOT/resume['id']/'scope.json')
        require(resume['checkpoint'] and old['identity']==scope['identity'] and old['policy']==scope['policy']
                and all(old['targets'].get(k)==v for k,v in scope['targets'].items()),
                '프로젝트 또는 허용 대상이 달라졌습니다. 기존 기록을 다른 대상에 넘기지 않고 새 세션으로 시작하세요.')
        previous = next((r for r in choices['lead'] if r['model']==resume['model']),None)
        require(previous or (cfg['automatic'] and not resume['unsafe']), '기존 모델을 사용할 수 없습니다.')
        lead = previous or lead
    if sprint:
        import sprint_guard
        if resume:
            require(old.get('permission') == scope['permission'] and
                    old.get('predictions') == scope['predictions'], '세션 권한 또는 자동 완성 설정이 변경되었습니다.')
        scope['sprint'], details = sprint_guard.repository(project)
        if resume:
            sprint_guard.compare(old.get('baseline'), scope['sprint'])
    warning = ''
    if cfg['mode']=='manual':
        warning = ('모델 직접 지정 · 자동 인계·자동 검토·다음 요청 자동 완성 꺼짐\n'
                   '잔여량을 확인할 수 없는 모델은 예비량을 보장하지 못합니다. 한도와 비용을 직접 확인하세요.\n')
        if policy.CATALOG_ONLY.intersection(scope['allowed'].values()):
            warning += '유료 API는 위임을 포함해 요청마다 과금될 수 있습니다. 비용에 동의할 때만 실행하세요.\n'
        warning += ''.join(f"{policy.ROLES[role][0]} · {rows[0]['model']} · {rows[0]['reason']}\n"
                           for role,rows in choices.items() if rows)
    message = (f"관리형 OMP · {label}\n{project}\n시작 · {lead['model']}\n" + warning
               + ('이전 대화 요약과 변경된 파일 경로가 허용 모델에 전달될 수 있습니다.\n' if resume else '')
               + '세션 권한 · '+permissions.LABELS[scope['permission']]+'\n'
               + ('다음 요청 자동 완성 · 답변마다 대화 전체를 모델에 한 번 더 전송합니다.\n' if scope['predictions'] else '')
               + '허용 모델 · '+', '.join(sorted(scope['allowed']))
               + '\n요청·코드·도구 결과가 허용 모델에 전달될 수 있습니다. 프로젝트와 모든 전송 대상을 확인하세요.'
               + ('\n목표·진행 요약과 파일 경로를 이 Mac에 저장합니다.' if cfg['checkpoint'] else '\n종료 후 인계 기록을 남기지 않습니다.')
               + ('\n읽기 전용 · 이 세션에서는 커밋할 수 없습니다.' if scope['permission']=='read' else
                  '\n선택 커밋용 대화·변경 기록은 이 Mac의 전용 임시 폴더에 두고 종료하면 지웁니다. 커밋 직전에 다시 승인합니다.'))
    if sprint:
        message += f"\n구독 예비량 · {cfg['reserve']}%\n{details}"
    session_id = None
    execution = secrets.token_hex(16) if timeline else None
    page = studio.Page('relay', Path(project))
    page.row('협업',project)

    def open_session():
        nonlocal session_id
        _require_access(scope['allowed'])
        session = resume or db.new(project, lead['id'], lead['model'], cfg['checkpoint'])
        if session['checkpoint']:
            session_id = session['id']
        folder = ROOT/session['id']
        command = folder/'MARU.command'
        ticket = folder/'ticket.json'
        app = binary.parents[2]
        opened = created = False
        try:
            if not resume:
                folder.mkdir(mode=0o700)
                created = True
            with lock(folder/'active'):
                if resume:
                    require(db.get(session['id'])==session,'체크포인트가 변경되었습니다. 다시 확인하세요.')
                require(not ticket.exists() or read(ticket)['expires']<time.time(),'이미 터미널에서 시작을 기다리는 세션입니다.')
                try:
                    receipt = dict(scope, execution=execution, terminal=terminal)
                    if not resume:
                        store(folder/'scope.json',receipt)
                    store(ticket, dict(expires=time.time()+90,terminal=terminal,scope=receipt))
                    command.unlink(missing_ok=True)
                    with command.open('x') as f:
                        os.fchmod(f.fileno(),0o700)
                        f.write('#!/bin/sh\nexec '+shlex.join([str(BASE/'maru'),'relay','attach',session['id']])+'\n')
                    if terminal=='ghostty':
                        w.run('/usr/bin/open','-na',app,'--args','-e','/bin/sh',command)
                    else:
                        w.run('/usr/bin/open','-a',app,command)
                    db.record(session['id'],dict(event='approval',execution=execution,terminal=terminal,
                                                 identity=scope['identity']),approved=True)
                    opened = True
                finally:
                    if not opened:
                        ticket.unlink(missing_ok=True)
                        command.unlink(missing_ok=True)
        finally:
            if not resume and not opened:
                db.clear(session['id'])
                if created:
                    clear_files(folder)
                    folder.rmdir()
        return label+'에 관리형 OMP 실행을 요청했습니다.'

    page.action('run','시작',message,open_session,[scope,terminal,resume])
    result = page.execute('run',token)
    if token:
        result['execution'] = execution
        if sprint:
            result['checkpoint'] = session_id
    return result


def single_model(model, *, predictions=False):
    """Pin auxiliary roles and disable cross-model retries outside managed sessions."""
    return overlay(policy.defaults(),dict.fromkeys(ROLES,()),model,[model],predictions=predictions)


def overlay(cfg, choices, model, allowed, *, predictions):
    def first(role):
        return next((r['model'] for r in choices[role] if r['model'] in allowed), model)
    roles = dict.fromkeys('default vision plan commit tiny memory widget'.split(), model)
    # OMP also uses @smol/@slow for auxiliary requests outside task dispatch.
    # In manual mode only the gated task hook may delegate to a different model.
    if cfg['mode']=='manual':
        roles.update(smol=model, slow=model, task=model, advisor=model)
    else:
        roles.update(smol=first('scout'), slow=first('review'), task=first('worker'), advisor=first('review'))
    # OMP walks a child-specific chain even with zero same-model retries. The
    # extension must independently authorize the next model before its request.
    recovery = cfg['automatic'] and len(allowed)>1 and cfg['mode']!='manual'
    providers = dict(cacheWarming='off',anthropic=dict(serverSideFallback=False,cacheKeepalive=False))
    if isinstance(allowed, dict) and 'antigravity' in allowed.values():
        # OMP applies this deadline to every provider in the session. Keep
        # the existing fallback deadline; allow longer when no switch is possible.
        providers.update(streamFirstEventTimeoutSeconds=35 if recovery else 90, streamIdleTimeoutSeconds=90)
    return dict(enabledModels=list(allowed), modelRoles=roles, prewalk=dict(enabled=False,auto='off'),
                retry=dict(enabled=recovery, maxRetries=0, usageAwareFallback=False, modelFallback=recovery,
                           fallbackChains=dict(default=[]),fallbackRevertPolicy='never',
                           usageReservePct=cfg['reserve'], usageReservePolicy='fail-closed'),
                task=dict(maxConcurrency=cfg['concurrency'], perCallModel='off', autoParallel='off',
                          peerMessaging=True, crossInstance=False, speculativeLaunch=False, prewalk=False,
                          eager='default', showResolvedModelBadge=True, completionProbe=False),
                codexResets=dict(autoRedeem5h='no',autoRedeemWeekly='no',expirySalvage=False),
                claudeResets=dict(autoRedeem5h='no',autoRedeemWeekly='no',autoRedeemFable='no'),
                advisor=dict(enabled=False), composer=dict(predictions=predictions,predictionAlternatives=predictions),
                recap=dict(enabled=False),
                autolearn=dict(enabled=False), memory=dict(backend='off'), modelPreset=None,
                providers=providers,
                autoResume=False, models=dict(noJudge=True,noSpotlight=True))


@contextmanager
def approved_session(db, folder, sid):
    require(folder.resolve()==folder, '세션 경로 확인 필요')
    ticket = folder/'ticket.json'
    # A fast terminal may reach attach before open(1) has returned and released the lock.
    require(ticket.exists(), '시작 승인이 만료되었습니다.')
    with lock(folder/'active',True):
        require(ticket.exists(), '시작 승인이 만료되었습니다.')
        session = db.get(sid)
        try:
            approval = read(ticket)
            ticket.unlink()
            (folder/'MARU.command').unlink(missing_ok=True)
            require(approval['expires']>=time.time(), '시작 승인이 만료되었습니다.')
            yield session, approval['scope']
        finally:
            if session['checkpoint']:
                if db.get(sid)['state'] in ('new','running'):
                    db.record(sid,dict(event='finish',state='interrupted'))
            else:
                db.discard(sid)
                clear_files(folder)
                folder.rmdir()


@contextmanager
def journal(folder, mode):
    """OMP attributes edits only with a session on disk. Keep it private and drop it on exit."""
    if mode=='read':
        yield ['--no-session']
        return
    path = folder/'session'
    shutil.rmtree(path,ignore_errors=True)
    path.mkdir(mode=0o700)
    # Closing the terminal signals OMP too. Outlive it so the transcript is still removed.
    previous = signal.signal(signal.SIGHUP,lambda *_:None)
    try:
        yield ['--session-dir',str(path)]
    finally:
        shutil.rmtree(path,ignore_errors=True)
        signal.signal(signal.SIGHUP,previous)


def sweep():
    """Remove transcripts left by a killed process. A running session holds its lock."""
    for path in (*ROOT.glob('*/session'), *ROOT.glob('*/runtime-*')):
        try:
            with lock(path.parent/'active'):
                shutil.rmtree(path,ignore_errors=True)
        except (OSError,ValueError):
            pass


def _acp_launcher(directory, binary):
    # Keep the native process and its stdout intact. Redirect only ACP diagnostics,
    # never read a user's unrelated CLI logs or pass the log to an agent.
    launcher = directory/'agy'
    launcher.write_text(f'''#!/bin/sh
if [ "$1" = acp ]; then
    umask 077
    set -- "$@" --cli_log_file "${{0%/*}}/acp-$$.log"
fi
exec {shlex.quote(str(binary))} "$@"
''')
    launcher.chmod(0o700)
    return str(launcher)


def _acp_throttled(directory, since):
    # OMP may only see a first-event timeout while agy backs off internally.
    # Attribute the signal to this session, not to a subscription quota.
    if not isinstance(since, (int,float)) or not 0 <= time.time()-since <= 180:
        return False
    if directory.is_symlink():
        return False
    start = time.strftime('%m%d %H:%M:%S', time.localtime(since))
    end = time.strftime('%m%d %H:%M:%S')
    for path in directory.glob('acp-*.log'):
        try:
            if path.is_symlink() or not path.is_file() or path.stat().st_mtime < since:
                continue
            with path.open('rb') as log:
                log.seek(max(0, os.fstat(log.fileno()).st_size-65536))
                for line in log:
                    if b'failed (transport error (ResourceExhausted, HTTP 429)' not in line:
                        continue
                    match = re.match(rb'^I(\d{4} [\d:]{8})\.\d+ +\d+ machine_generate\.go:\d+\] Run: attempt \d+ failed ', line)
                    if match:
                        at = match[1].decode('ascii')
                        # Native log timestamps omit the year.
                        if start <= at <= end or (start > end and (at >= start or at <= end)):
                            return True
        except OSError:
            continue
    return False


def attach(db, cfg, sid):
    import agent_hub
    folder = ROOT/sid
    with approved_session(db,folder,sid) as (session,scope):
        project = session['project']
        personal()
        snap, _ = snapshot(db,cfg,refresh='sprint' in scope or 'local' in scope['allowed'].values())
        choices = policy.routes(cfg,snap)
        actual = scope_for(project,cfg,choices,snap)
        if 'sprint' in scope:
            import sprint_guard
            sprint_guard.compare(scope['sprint'], sprint_guard.repository(project)[0])
        require(actual['identity']==scope['identity'] and actual['policy']==scope['policy']
                and actual['permission']==scope.get('permission')
                and actual['predictions']==scope.get('predictions')
                and all(scope['targets'].get(k)==v for k,v in actual['targets'].items()), '실행 대상이 달라졌습니다. 다시 확인하세요.')
        model = session['model']
        if model not in [r['model'] for r in choices['lead']]:
            require(cfg['automatic'] and not session['unsafe'], '시작 모델을 사용할 수 없습니다.')
            model = choices['lead'][0]['model']
        binary = agent_hub.executable('omp')
        require(binary==scope['omp'] and os.access(binary,os.X_OK),'OMP 설치 상태를 확인하세요.')
        scope.update(allowed=actual['allowed'], targets=actual['targets'])
        if scope.get('execution') and os.isatty(0):
            scope.update(tty=os.ttyname(0), owner=os.getpid())
        store(folder/'scope.json',scope)
        (folder/'delegations.json').unlink(missing_ok=True)
        env = {k:v for k,v in os.environ.items() if k in ('HOME','PATH','USER','LOGNAME','SHELL','TERM','TERM_PROGRAM','COLORTERM','TMPDIR','LANG','SSH_AUTH_SOCK','LC_CTYPE')}
        env.update(MARU_RELAY_ID=sid,MARU_RELAY_CLI=str(BASE/'maru'),MARU_RELAY_PROJECT=project)
        if scope.get('execution'):
            env['MARU_RELAY_EXECUTION'] = scope['execution']
        mode = scope['permission']
        env['MARU_RELAY_PERMISSION'] = mode
        with tempfile.TemporaryDirectory(dir=folder,prefix='runtime-') as tmp, journal(folder,mode) as storage:
            if 'antigravity' in actual['allowed'].values():
                import relay_usage
                binary_path = relay_usage.agy_binary()
                require(binary_path, 'Antigravity CLI 설치 상태를 확인하세요.')
                env['PI_AGY_PATH'] = _acp_launcher(Path(tmp), binary_path)
                scope['acp'] = Path(tmp).name
                store(folder/'scope.json',scope)
            config = Path(tmp)/'session.yml'
            store(config,overlay(cfg,choices,model,actual['allowed'],predictions=actual['predictions']))
            args = [binary,*storage,'--config',str(config),'--no-extensions',
                    '--trusted-extension',str(BASE/'relay_session.ts'),'--model',model,
                    '--no-judge','--no-spotlight','--no-title','--service-tier','none',*permissions.arguments('omp',mode,managed=True)]
            if set(actual['allowed'].values())=={'local'}:
                args += ['--offline','--no-skills','--only-mcp','maru-local-none']
            _require_access(actual['allowed'])
            code = subprocess.call(args,cwd=project,env=env)
        if session['checkpoint']:
            import sprint_guard
            # Older and non-Git sessions remain readable but cannot be resumed via a sprint.
            try:
                baseline, _ = sprint_guard.repository(project)
            except (ValueError, OSError, subprocess.SubprocessError):
                baseline = None
            store(folder/'scope.json', dict(scope, baseline=baseline))
            if code == 0 and baseline and scope.get('execution') and scope.get('terminal') == 'ghostty':
                from team_run_handoff import after_exit
                after_exit(db, sid, scope, baseline)
        require(code==0,'OMP가 중단되었습니다. 사용량과 인계 기록을 확인하세요.')


def clear_files(folder):
    shutil.rmtree(folder/'session',ignore_errors=True)
    for name in ('scope.json','ticket.json','MARU.command','cooldown.json','delegations.json','active','routing'):
        (folder/name).unlink(missing_ok=True)


def event(db,cfg,sid,data):
    from relay_timeline import active, observation
    folder = ROOT/sid
    # Keep per-launch bindings and the SQLite receipt in the same order. Never
    # hold a SQLite writer lock across a usage probe or repository inspection.
    with lock(folder/'routing',True):
        scope = read(folder/'scope.json')
        tracked = bool(scope.get('execution'))
        action = data['event']
        if tracked:
            parent = scope['execution']
            require(data.get('parent') == parent and active(folder), '실행 승인이 변경되었습니다.')
            if action != 'subagent':
                assignment = data['assignment']
                require((assignment==parent) == (data.get('role','lead')=='lead') and
                        data.get('agent',assignment)==assignment, '실행 단계와 위임 정보를 확인하세요.')
        else:
            require(not any(key in data for key in ('parent','assignment','sequence')), '실행 승인이 변경되었습니다.')
        session = db.get(sid,receipt=data)
        stale = {'blocked':'이미 처리했거나 종료된 실행입니다.'}
        if session is None:
            require(tracked,stale['blocked'])
            return stale
        project = session['project']
        require(data['project']==project, '다른 프로젝트로 인계할 수 없습니다.')
        if action=='memo':
            require(session['checkpoint'] and data.get('role','lead')=='lead','인계 기록 저장을 먼저 켜세요.')
            # Only the note and its receipt are authoritative, never caller-supplied routing or counters.
            memo = dict(event='memo',goal=data['goal'])
            if tracked:
                memo.update(parent=parent,assignment=assignment,sequence=data['sequence'])
            data,reply = memo,{'ok':True}
        else:
            reply = _route_event(db,cfg,sid,data,session,folder,project,scope)
        progress = observation(folder,session,data,reply) if tracked else None
        if action in ('check','rejected') or ('blocked' in reply and action!='failure'):
            if progress and not db.advance(sid,parent,assignment,data['sequence'],*progress):
                return stale
        elif action!='subagent':
            if tracked and not progress:
                return reply  # A late retry report belongs to a superseded binding.
            route = None
            if 'model' in reply and reply['model'] != session['model']:
                route = dict(id=scope['allowed'][reply['model']],model=reply['model'])
            if db.record(sid,data,route=route,blocked='blocked' in reply,progress=progress) is None:
                return stale
        return reply


def _route_event(db,cfg,sid,data,session,folder,project,scope):
    import ops
    action = data['event']
    role = data.get('role','lead')
    require(role in ROLES,'지원하지 않는 역할입니다.')
    selector = data.get('provider','')+'/'+data.get('model','')
    provider = scope['allowed'].get(selector)
    # The journal accepts native provider + model. Do not qualify a nested ID twice.
    delegations = folder/'delegations.json'
    if action in ('record','tool','finish'):
        require(action!='record' or provider, '허용되지 않은 모델의 응답입니다.')
        db.check_result(data)
        return {'ok':True}
    require(cfg['enabled'] and ops.digest(cfg)==scope['policy'], '협업 설정 변경 · 새 세션에서 다시 승인하세요.')
    personal()
    root = Path(project)
    info = root.stat()
    require(root.resolve()==root and [info.st_dev,info.st_ino]==scope['identity'], '프로젝트 경로가 변경되었습니다.')
    if action in ('check','rejected'):
        import lab_inference
        if action == 'check':
            prefs = permissions.load()
            require(permissions.effective(project,prefs) == scope.get('permission') and
                    (not scope.get('predictions') or permissions.predictions_enabled(prefs)),
                    '세션 권한 또는 자동 완성 설정이 변경되었습니다. 다시 승인하세요.')
        require(provider and lab_inference.target(selector)==scope['targets'][selector], '승인되지 않은 전송 대상입니다.')
        if action=='check':
            require_collaboration(selector)
        if role=='lead':
            require(selector==session['model'], '진행 중인 작업과 모델이 다릅니다.')
        else:
            bindings = read(delegations) if delegations.exists() else {}
            key = data['agent']
            assigned = bindings.get(key)
            if not assigned and action=='check' and data.get('definition'):
                # A definition can spawn several parallel workers. Pin each
                # runtime id separately so one failure never retargets peers.
                require(re.fullmatch('[0-9a-f]{64}',key),'위임 ID 확인 필요')
                assigned = bindings.get(data['definition'])
                require(assigned and assigned['model']==selector,'위임 모델을 확인하세요.')
                bindings[key] = dict(assigned,runtime=True)
                store(delegations,bindings)
            require(assigned,'위임 기록을 확인하세요.')
            require(not scope.get('execution') or bindings[key].get('runtime'), '승인된 위임을 확인하세요.')
            if action=='check' and data.get('fallbackFrom'):
                require(cfg['automatic'] and assigned['model']==data['fallbackFrom'] and
                        selector in assigned['remaining'] and assigned['role']==role,
                        '승인된 대체 모델이 아닙니다.')
                snap,_ = snapshot(db,cfg)
                require(any(row['model']==selector for row in policy.select(cfg,snap,role,scope=scope['allowed'])),
                        '대체 모델의 잔여량과 연결을 확인하세요.')
                # OMP can skip a provider in cooldown. Consume the whole prefix
                # so no failed, skipped, or previously used model can be revisited.
                chain = assigned['remaining']
                assigned = bindings[key] = dict(assigned,model=selector,remaining=chain[chain.index(selector)+1:])
                store(delegations,bindings)
            require(assigned['model']==selector, '위임한 모델과 실행 모델이 다릅니다.')
            role = assigned['role']
        if action=='rejected':
            with lock(ROOT/'usage.lock',True):
                blocked = rejected_models()
                kind = data.get('kind')
                # A minute can elapse while the replacement scouts are working.
                # Avoid immediately assigning the stalled model again next turn.
                seconds = {'limit':300, 'network':600 if provider=='antigravity' else 60}.get(
                    kind,86400 if provider=='copilot' else 1800)
                acp = scope.get('acp','')
                throttled = (provider=='antigravity' and kind=='network' and bool(re.fullmatch(r'runtime-[a-z0-9_-]+',acp))
                             and _acp_throttled(folder/acp,data.get('since')))
                key = 'quota:'+policy.agy_family(selector) if provider=='antigravity' and kind=='limit' else selector
                if throttled:
                    key = 'acp429:'+selector
                blocked[key] = max(blocked.get(key,0), time.time()+seconds)
                store(ROOT/'rejected-models.json',blocked)
            return dict(ok=True,role=role,acpThrottled=throttled)
        return dict(ok=True,role=role)
    require(action in ('start','turn','subagent','failure'), '알 수 없는 협업 요청입니다.')
    require((action=='subagent') == (role!='lead'), '관리 세션의 역할을 확인하세요.')
    if action=='failure':
        require(provider and data.get('kind') in ('limit','network'), '자동 전환할 수 없는 오류입니다.')
    cooldown = folder/'cooldown.json'
    excluded = read(cooldown) if cooldown.exists() else {}
    now = time.time()
    excluded = {k:v for k,v in excluded.items() if v>now}
    if action=='failure':
        require(selector==session['model'], '진행 중인 작업과 모델이 다릅니다.')
        # A rejected model or exhausted family need not disable the other
        # approved choices on this provider. Never bypass a network outage.
        blocked = rejected_models()
        scoped = (provider == 'copilot' and selector in blocked or
                  provider == 'antigravity' and (selector in blocked or
                      'quota:'+policy.agy_family(selector) in blocked))
        if not scoped or data['kind']=='network':
            excluded[provider]=now+(300 if data['kind']=='limit' else 60)
            store(cooldown,excluded)
    snap, _ = snapshot(db,cfg,refresh=action=='failure')
    permitted = model_access.checker('collaboration')
    allowed = {m:p for m,p in scope['allowed'].items() if permitted(m)}
    candidates = policy.select(cfg,snap,role,exclude=excluded,scope=allowed)
    main = role=='lead' and action!='subagent'
    current = next((r for r in candidates if r['model']==session['model']),None)
    if main and current:
        candidates.remove(current)
        candidates.insert(0,current)
    changing = main and not current
    if not candidates or ((changing or action=='failure') and (not cfg['automatic'] or session['unsafe'])):
        return {'blocked':'작업 중지 · 미결 작업, 자동 전환 설정 및 대체 모델 잔여량을 확인하세요.'}
    picked = candidates[0]
    context = db.context(sid) if action=='start' and main else ''
    if action=='subagent':
        agent = data['agent']
        require(isinstance(agent,str) and re.fullmatch('[0-9a-f]{64}',agent), '위임 대상을 확인하세요.')
        bindings = read(delegations) if delegations.exists() else {}
        chain = [r['model'] for r in candidates[1:]] if cfg['automatic'] else []
        bindings[agent] = dict(role=role,model=picked['model'],remaining=chain)
        store(delegations,bindings)
    return dict(model=picked['model'], priority=[r['model'] for r in candidates],allowed=list(allowed),
                automatic=cfg['automatic'],quiet=cfg['quiet'],review=cfg['review'],context=context,
                localOnly=set(allowed.values())=={'local'},concurrency=cfg['concurrency'],
                notice=('인계 · '+picked['model']+' · '+picked['reason']) if changing else '')


def main(action,data,*,sprint_project=None):
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(ROOT.resolve()==ROOT and ROOT.stat().st_uid==os.getuid(),'협업 기록 경로를 확인하세요.')
    if action=='purge-cache':
        with lock(ROOT/'usage.lock',True):
            for name in ('local.json','usage.json','rejected-models.json'):
                (ROOT/name).unlink(missing_ok=True)
        return {'message':'협업 사용량 캐시를 비웠습니다.'}
    if action=='save':
        store(ROOT/'settings.json',policy.validate(data))
        return {'message':'저장했습니다. 실행 중인 관리형 세션은 설정 변경 시 다시 시작하세요.'}
    dashboard = action in ('status','dashboard')
    cfg = settings(for_display=dashboard)
    db = Journal(ROOT/'sessions.sqlite3')
    if dashboard:
        import relay_usage
        try:
            personal()
        except (ValueError,OSError):
            snap, metrics = relay_usage.unavailable(), db.metrics()
            local_only = True
        else:
            snap, metrics = snapshot(db,cfg,dashboard=True,refresh=action=='status')
            local_only = cfg['mode']=='local'
        choices = policy.routes(cfg,snap,dashboard=True)
        relay_usage.attach_usage(snap,local_only=local_only)
        return dict(settings=cfg,snapshot=snap,routes=choices,metrics=metrics,sessions=db.sessions())
    token = None
    if action in ('launch','resume','attach'):
        sweep()
    if action in ('launch','resume'):
        token = data.get('token')
        require(isinstance(token,str) and token,'실행 승인이 필요합니다.')
    if action in ('plan','launch'):
        return launch(db,cfg,data['project'],data.get('terminal'),token,sprint_project=sprint_project,
                      timeline=data.get('timeline',True))
    sid = data['id']
    require(re.fullmatch('[a-f0-9]{32}',sid),'작업 기록을 확인하세요.')
    if action=='event':
        return event(db,cfg,sid,data)
    if action=='attach':
        return attach(db,cfg,sid)
    if action in ('resume-plan','resume'):
        folder = ROOT/sid
        require(folder.resolve()==folder and folder.is_dir(),'세션 경로 확인 필요')
        with lock(folder/'active'):
            ticket = folder/'ticket.json'
            require(not ticket.exists() or read(ticket)['expires']<time.time(),'이미 터미널에서 시작을 기다리는 세션입니다.')
            session = db.get(sid)
            require(session['state'] in ('interrupted','completed'),'종료된 체크포인트만 이어서 할 수 있습니다.')
        return launch(db,cfg,session['project'],data.get('terminal'),token,resume=session,sprint_project=sprint_project,
                      timeline=data.get('timeline',True))
    require(action=='clear','협업 명령을 확인하세요.')
    db.get(sid)
    folder = ROOT/sid
    if folder.exists():
        with lock(folder/'active'):
            db.clear(sid)
            clear_files(folder)
        folder.rmdir()
    else:
        db.clear(sid)
    return {'message':'이 Mac의 인계 기록을 삭제했습니다.'}


if __name__=='__main__':
    try:
        verb = sys.argv[1]
        if verb=='attach':
            body = {'id':sys.argv[2]}
        elif verb in ('status','dashboard','purge-cache'):
            body = {}
        else:
            body = json.loads(sys.stdin.buffer.read(65536))
        result = main(verb,body)
        if result is not None:
            print(json.dumps(result,ensure_ascii=False,allow_nan=False))
    except (OSError,ValueError,KeyError,IndexError,TypeError,AttributeError,RecursionError,sqlite3.Error,subprocess.SubprocessError) as exc:
        message = str(exc) if isinstance(exc,ValueError) and not isinstance(exc,json.JSONDecodeError) else '협업 요청과 기록을 확인하세요.'
        if sys.argv[1:2]==['event']:
            print(json.dumps({'blocked':message},ensure_ascii=False))
        else:
            sys.exit(message)
