"""Local, one-use review ownership. No commands, model requests or launch grants."""
from contextlib import contextmanager
import os
from pathlib import Path
import re
import secrets
import time

import agent_hub
import herdr_spaces
import ops
import portfolio
import relay
import relay_timeline
import session_permissions as permissions
import sprint_guard
import terminal_handoff as terminal
from workbench import require
from workspace_map import digest

CHANGED = '검토한 실행·담당·권한 또는 결과가 달라졌습니다. 영수증을 다시 조회하세요.'
BARRIER = '모바일 공유·처리 대기 또는 회수 상태를 확인하세요. 조회만 허용합니다.'
SCOPES = {'watch':'이 실행의 종료 후 전용 탭 대기', 'transfer':'검토 기록 작성권 한 명에게 이전',
          'verify':'직접 대조한 결과를 검토 완료로 기록', 'release':'선택한 전용 탭의 대기만 종료',
          'revoke':'이 작업의 검토 권한과 정리 승인 회수'}


def _stamp(path):
    try:
        info = path.lstat()
        return [info.st_dev, info.st_ino, info.st_ctime_ns]
    except FileNotFoundError:
        return None


def _gate(project):
    import mobile_resume
    mobile = mobile_resume.barrier()
    require(mobile['active'] is False and mobile['pending'] is False and
            isinstance(mobile['generation'], str) and mobile['generation'], BARRIER)
    policy = permissions.load()
    require(permissions.effective(project, policy) != 'read', '읽기 전용 세션은 인계를 조회만 할 수 있습니다.')
    return digest(mobile['generation'], policy, _stamp(permissions._path()), _stamp(relay.ROOT/'settings.json'),
                  _stamp(relay.model_access.PATH))


@contextmanager
def _write_gate(project, expected):
    # Same order and lock files as the mobile and permission writers. A stop +
    # restart with identical preferences still changes the observed generation.
    root = herdr_spaces.ROOT
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(root.resolve() == root and root.stat().st_uid == os.getuid(), BARRIER)
    with relay.lock(root/'mobile.lock', True), permissions.preference_lock():
        require(expected and _gate(project) == expected, BARRIER)
        yield


def _caller(session):
    pid = os.getppid()
    boot = terminal.capture('/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid')
    require(boot and re.fullmatch('[a-f0-9]{32}', session), CHANGED)
    return dict(pid=pid, birth=terminal.birth(pid), boot=boot, session=session)


def _project(project):
    root = Path(project)
    require(root.is_absolute() and root.resolve() == root and root.is_dir() and
            root not in (relay.w.HOME, Path('/')) and project in agent_hub.projects()[0]
            and portfolio.personal_project(root) and relay.ROOT.resolve() == relay.ROOT, '등록된 개인 프로젝트를 확인하세요.')
    info = root.stat()
    return [info.st_dev, info.st_ino]


def _herdr(project):
    """The existing desktop verifier binds server birth, pane set, process and permission."""
    data = herdr_spaces.inventory()
    project_id = next((p['id'] for p in data['projects'] if p['path'] == project and p['personalAllowed']), None)
    rows = []
    for space in data['spaces']:
        if not project_id or not space['managed'] or space['project'] != project_id:
            continue
        for agent in space['agents']:
            kind = herdr_spaces._kind(dict(agent=agent['kind']))
            if not agent['ticket'] or kind not in ('omp', 'codex', 'claude'):
                continue
            key = digest(space['id'], agent['ticket'])
            ready = agent['state'] in herdr_spaces.READY
            suffix = agent.get('name', '')[-4:]
            label = suffix if re.fullmatch('[a-f0-9]{4}', suffix) else key[:8]
            rows.append(dict(id=key, label=f'Herdr · {kind.upper()} · {label}', ready=ready,
                             project=project_id, space=space['id'], ticket=agent['ticket']))
    return rows


def _roster(project):
    try:
        return _herdr(project), ''
    except terminal.UNAVAILABLE:
        return [], 'Herdr 영수증 확인 실패 · Herdr 연결과 권한을 확인하세요.'


def _public_target(row):
    return {k:row[k] for k in ('id','label','ready')}


def _targets(db, project, key, identity):
    rows, issue = _roster(project)
    targets = [_public_target(row) for row in rows if row['ready']]
    for item in db.timeline(project):
        if item['id'] == key or [item['device'], item['inode']] != identity:
            continue
        agents = item['agents']
        if not agents or agents[0]['stage'] not in ('ready', 'answered', 'success'):
            continue
        if any(a['stage'] not in ('closed_success', 'closed_failed', 'closed_refused') for a in agents[1:]):
            continue
        scope = relay_timeline._live(item, project, agents)
        if not relay_timeline._has_tty(scope) or scope['permission'] == 'read':
            continue
        try:
            pid = scope['owner']
            if '/dev/' + terminal.capture('/bin/ps', '-p', str(pid), '-o', 'tty=') != scope['tty']:
                continue
            uid = digest(item['id'], scope, terminal.birth(pid), agents[0]['sequence'])
        except terminal.UNAVAILABLE:
            continue
        targets.append(dict(id=uid, label='관리형 OMP · ' + item['id'][:8], ready=True))
    return sorted(targets, key=lambda item:item['id']), issue


def _neighbors():
    sessions = herdr_spaces._sessions()
    servers, tabs = [], []
    for path in sessions.values():
        stamp, snapshot = herdr_spaces.mapping.inspect_session(path)
        servers.append(stamp)
        for pane in snapshot['panes']:
            require(pane.get('tab_id') and pane.get('terminal_id'), terminal.MANUAL)
            tabs.append(digest(stamp, pane['tab_id'], pane['terminal_id']))
    require(sessions == herdr_spaces._sessions(), terminal.MANUAL)
    return sorted(servers + tabs)


def _survivors(entry, receipt):
    before = entry['before']
    surface = before['surface']
    try:
        neighbors = _neighbors()
        servers = 'Herdr 유지' if neighbors == before['neighbors'] else 'Herdr 상태 변경 · 직접 확인'
    except terminal.UNAVAILABLE:
        servers = 'Herdr 미확인'
    try:
        tabs = terminal.tabs(surface)
        result = '선택한 탭만 닫힘' if tabs == surface['siblings'] else '탭 목록 변경 · 직접 확인'
        after = [x[:12] for x in tabs]
    except terminal.UNAVAILABLE:
        after, result = [], '탭 목록 미확인 · 수동 확인'
    return dict(receipt, result=result + ' · ' + servers, before=[x[:12] for x in [surface['tab'], *surface['siblings']]],
                after=after, servers=[x[:12] for x in before['neighbors']])


def _relay(db, project, key, identity, entry):
    row = db.handoff(key)
    require(row['project'] == project and [row['device'], row['inode']] == identity, CHANGED)
    agents = row['agents']
    closed = sum(a['stage'] == 'closed_success' for a in agents)
    proof = dict(actor='관리형 OMP · ' + key[:8], generation=row['generation'], sha='',
                 location='작업 공간 → 실행 영수증', check=f'성공 종료 보고 {closed}/{len(agents)}명',
                 children=len(agents)-1, reason='', surface=None, ended=False, watchable=False,
                 revision=digest(row), deadline=0)
    if not row['checkpoint'] or not row['latest']:
        return dict(proof, reason='기록 저장 해제 또는 재개된 이전 실행입니다.')
    folder = relay.ROOT / row['session']
    require(folder.resolve() == folder, CHANGED)
    scope = relay.read(folder/'scope.json')
    require(scope['execution'] == key and scope['project'] == project and scope['identity'] == identity
            and scope['terminal'] == row['terminal'], CHANGED)
    active = relay_timeline.active(folder)
    live = relay_timeline._live(row, project, agents) if active else None
    if active:
        require(live == scope, CHANGED)
    else:
        relay.personal()
        require(scope['policy'] == ops.digest(relay.settings()) and
                scope['permission'] == permissions.effective(project), CHANGED)
    # _live checks non-closed agents only. Recheck the original grant even
    # while the now-idle terminal is waiting for its cleanup decision.
    relay._require_access(scope['allowed'])
    baseline = scope.get('baseline') or {}
    start = scope.get('sprint') or entry.get('watch') or baseline
    proof['sha'] = start.get('head', '')
    proof['revision'] = digest(row, scope, active)
    if row['unsafe'] or row['outage'] is not None or (folder/'ticket.json').exists():
        return dict(proof, reason='미확인 쓰기·복구 또는 재개 대기 중입니다.')
    if row['external']:
        return dict(proof, reason='독립 실행 명령의 자식 작업 종료를 증명할 수 없습니다. 직접 대조하세요.')
    try:
        rows = terminal.processes()
        members = terminal.occupants(scope, rows)
    except terminal.UNAVAILABLE:
        return dict(proof, reason=terminal.MANUAL)
    if active and row['terminal'] == 'ghostty':
        try:
            proof['surface'] = terminal.observe(scope, rows, idle=bool(entry.get('holding')))
        except terminal.UNAVAILABLE:
            proof['surface'] = None
    if active and not entry.get('holding'):
        if proof['surface'] and agents[0]['stage'] in ('ready','working','question','success','answered','delegating','tool'):
            proof.update(watchable=True, sha=proof['sha'] or sprint_guard.repository(project)[0]['head'])
        remaining = len(members - {scope['owner']})
        return dict(proof, reason=f'원래 TTY·자식 프로세스 {remaining}개 연결 · 기존 작업을 먼저 마치세요.')
    if active:
        if not proof['surface'] or proof['surface']['identity'] != entry['watch']['surface'] or entry['until'] <= time.time():
            return dict(proof, reason=terminal.MANUAL)
        proof['deadline'] = entry['until']
    elif members or scope['owner'] in rows:
        if scope['owner'] in rows:
            members.add(scope['owner'])
        return dict(proof, reason=f'원래 TTY·실행자에 {len(members)}개 프로세스가 남았습니다. 수동 확인하세요.')
    if closed != len(agents) or row['state'] != 'completed':
        return dict(proof, reason='실패·거절·중단 또는 자식 작업 결과 미확인입니다. 영수증부터 대조하세요.')
    current, _ = sprint_guard.repository(project)
    if not baseline or current != baseline or proof['sha'] != current['head']:
        return dict(proof, reason='기준 SHA 또는 작업 결과가 변경되었습니다. 새 판본을 검토하세요.')
    return dict(proof, ended=True, revision=digest(proof['revision'], current))


def _team(team, state, project, body, identity):
    run, task = team.find(state, body['runID'], body['taskID'])
    require(run['project'] == project and run.get('identity') == identity, CHANGED)
    proof = dict(actor='팀 OMP · ' + (task['owner'][:8] or '배정 전'), generation=task['generation'],
                 sha=run['baseSHA'], children=0, location='가동 현황 → 격리 폴더 → 검토 사본',
                 check=task['check'] or '검사 전', ended=False, watchable=False, surface=None, reason='',
                 revision=digest(run['revision'], task, run['spent'], run['dailySpent']), deadline=run['expires'])
    if not team.valid(state, run) or state.get('unverified') or state.get('cooldown', 0) > team.now():
        return dict(proof, reason='승인·기기·한도 또는 기존 배정 대조가 필요합니다.')
    if run['spent'] > run['budget'] - run['reserve'] or run['dailySpent'] > run['daily']:
        return dict(proof, reason='비용 한도를 초과했습니다.')
    if task['status'] != 'review' or task['leaseUntil'] or not task['owner'] or task['reviewer'] != '하루':
        return dict(proof, reason='실행 중·결과 미확인 또는 검토 종료 상태입니다. 가동 현황을 확인하세요.')
    folder = team.ROOT/run['runID']/(task['taskID']+'-'+str(task['attempt']))
    require(str(folder/'tree') == task['tree'] and folder.resolve() == folder, CHANGED)
    if team.head(project) != run['baseSHA'] or team.artifact(folder, task) != task['artifactDigest']:
        return dict(proof, reason='기준 SHA 또는 격리 결과가 변경되었습니다.')
    return dict(proof, ended=True, check=proof['check']+' · '+task['artifactDigest'][:12])


def _observe(team, state, body, caller, entry):
    project, key = body['project'], body['taskID']
    identity = _project(project)
    db = relay.Journal(relay.ROOT/'sessions.sqlite3')
    proof = (_team(team, state, project, body, identity) if body.get('runID') else
             _relay(db, project, key, identity, entry))
    gate = ''
    try:
        gate = _gate(project)
    except terminal.UNAVAILABLE:
        proof['reason'] = '읽기 권한·' + BARRIER
    source = digest(key, body.get('runID',''), identity, proof['revision'], gate, caller)
    actions, targets, issue = [], [], ''
    owner, watch = entry.get('owner'), entry.get('watch')
    reviewed = entry.get('reviewed', False)
    now = team.now()
    active = gate and not state['stopped'] and not entry.get('pending') and not entry.get('released')
    if state['stopped']:
        proof['reason'] = '전체 정지 중입니다. 중지한 승인은 복원되지 않습니다.'
    if entry.get('pending'):
        proof['reason'] = '정리 결과 미확인 · 재실행하지 말고 영수증을 조회하세요.'
    if active and watch and (watch['caller'] != caller or watch['gate'] != gate or entry.get('manual')):
        active = False
        proof['reason'] = '대기 세대 또는 접근 권한이 변경되었습니다. 회수 후 수동 정리하세요.'
    if active and proof['watchable'] and not watch:
        actions.append('watch')
    neighbors = []
    if active and proof['ended']:
        targets, issue = _targets(db, project, key, identity)
        if owner:
            if (owner['source'] == source and owner['until'] > now and owner['target'] in targets):
                if not reviewed:
                    actions.append('verify')
                elif entry.get('holding') and proof['surface']:
                    try:
                        neighbors = _neighbors()
                        actions.append('release')
                    except terminal.UNAVAILABLE:
                        proof['reason'] = 'Herdr 공유 상태 확인 실패 · 수동 정리하세요.'
            else:
                proof['reason'] = '담당 세션·세대·권한 또는 기한 변경 · 인계를 회수하세요.'
        elif targets:
            actions.append('transfer')
        else:
            proof['reason'] = '같은 프로젝트의 승인된 다른 OMP·Claude·Codex 입력 대기 세션이 필요합니다.'
    if (owner or watch) and not entry.get('released'):
        actions.append('revoke')
    surface = proof['surface']
    next_step = next((SCOPES[a] for a in actions if a != 'revoke'), '영수증 대조 · 재실행 금지')
    revision = digest(source, entry.get('epoch',0), proof, targets, actions, neighbors)
    card = dict(id=key, revision=revision, actor=proof['actor'], generation=proof['generation'],
                children=proof['children'], sha=proof['sha'], location=proof['location'], check=proof['check'],
                confirmed='검토 완료' if reviewed else '실행 종료와 판본 대조' if proof['ended'] else '실행 영수증',
                unknown='외부 반영·배포는 미확인' if reviewed else '사용자 결과 검토 전 · 외부 반영 미확인',
                reason=proof['reason'], issue=issue, next=next_step, scope='이 작업의 로컬 결과 검토 기록 1건',
                reviewer=entry.get('reviewer','사용자 확인 대기'), recovery='기준 SHA · 실행 영수증 · 새 세대로 다시 검토',
                owner=owner['target']['label'] if owner else '',
                until=owner['until'] if owner else proof['deadline'] or (watch or {}).get('expires',0),
                epoch=entry.get('epoch',0), actions=actions, targets=targets, history=entry.get('history',[])[-16:],
                tab=surface['tab'][:12] if surface else '', holding=bool(entry.get('holding')),
                cleanup='승인한 전용 대기 종료 · 탭이 남으면 수동 정리' if entry.get('released') else
                        '검토 후 이 전용 탭만 정리 가능' if 'release' in actions else terminal.MANUAL)
    return card, dict(source=source, gate=gate, surface=surface, neighbors=neighbors)


def _revoke(entry):
    if entry.get('pending'):
        terminal.finish(entry, '정리 승인 회수 · 수동 확인 필요')
    for name in ('owner','watch','until','holding','manual','reviewed','reviewer'):
        entry.pop(name, None)
    entry['epoch'] = entry.get('epoch', 0) + 1


def stop(state):
    for entry in state.get('handoffs', {}).values():
        if entry.get('owner') or entry.get('watch') or entry.get('plans'):
            _revoke(entry)
            entry.setdefault('history', []).append(dict(id=secrets.token_hex(16), action='revoke', at=int(time.time()),
                epoch=entry['epoch'], result='긴급 정지 · 승인 회수', pending=False))


def _apply(team, state, body, caller, entry, plan, card, proof):
    action, now = plan['action'], team.now()
    target = plan['target']
    if action == 'revoke':
        _revoke(entry)
    else:
        if action == 'watch':
            entry['watch'] = dict(caller=caller, gate=proof['gate'], head=card['sha'],
                                  surface=proof['surface']['identity'], expires=plan['until'])
        elif action == 'transfer':
            entry['owner'] = dict(target=target, source=proof['source'], until=plan['until'])
        elif action == 'verify':
            if body.get('runID'):
                run, job = team.find(state, body['runID'], body['taskID'])
                team.control(state, 'accept', dict(actor='user', runID=body['runID'], taskID=body['taskID'],
                             revision=run['revision'], generation=job['generation']), handoff=True)
            entry.update(reviewed=True, reviewer='이 Mac 사용자 · '+entry['owner']['target']['label'])
        elif action == 'release':
            entry['before'] = dict(id=plan['id'], surface=proof['surface'], neighbors=proof['neighbors'])
            entry['pending'] = dict(id=plan['id'], expires=plan['expires'], source=proof['source'])
        entry['epoch'] = entry.get('epoch', 0) + 1
    result = SCOPES[action] + (' · '+target['label'] if target else '')
    return dict(id=plan['id'], at=now, epoch=entry['epoch'], action=action, pending=action=='release',
                result='정리 요청 대조 중 · 영수증 조회 필요' if action=='release' else result,
                generation=card['generation'], sha=card['sha'], check=card['check'],
                reviewer=entry.get('reviewer',card['reviewer']))


def dispatch(team, body):
    require(body.get('actor') == 'user', '이 Mac의 사용자만 직접 검토할 수 있습니다.')
    phase = body['phase']
    if phase in ('roster','focusHerdr'):
        _project(body['project'])
        rows, issue = _roster(body['project'])
        if phase == 'focusHerdr':
            row = next((r for r in rows if r['id'] == body['target']), None)
            require(row, CHANGED)
            herdr_spaces.select('focus-agent',row['project'],row['space'],row['ticket'])
        return dict(targets=[_public_target(row) for row in rows], issue=issue)
    key = body['taskID']
    require(re.fullmatch('[a-f0-9]{32}', key), CHANGED)
    caller = _caller(body['session'])
    with team.transaction() as state:
        entry = state.get('handoffs', {}).get(key, {})
        if phase in ('receipt','commit','cancel'):
            request = body['request']
            receipt = next((r for r in entry.get('history', []) if r['id'] == request), None)
            if receipt:
                if phase == 'receipt' and entry.get('released') and entry['before']['id'] == request:
                    return _survivors(entry, receipt)
                return receipt
            if phase == 'receipt':
                unused = entry.get('plans', {}).get(request)
                expired = unused and unused['expires'] <= team.now()
                return dict(id=request, action='unknown', at=team.now(), epoch=entry.get('epoch',0),
                            pending=not expired, result='승인 만료 · 적용하지 않음' if expired else
                            '처리 여부 미확인 · 재실행하지 말고 영수증을 다시 조회하세요.')
            plan = entry.get('plans', {}).get(request)
            require(plan and caller == plan['caller'] and digest(body['project'],body.get('runID','')) == plan['project'], CHANGED)
            del entry['plans'][request]
            result = '승인 취소' if phase == 'cancel' else CHANGED
            receipt = dict(id=request, action=plan['action'], at=team.now(), epoch=entry.get('epoch',0), pending=False, result=result)
            if phase == 'commit' and body.get('approved') is True and body.get('revision') == plan['revision']:
                try:
                    card, proof = _observe(team, state, body, caller, entry)
                    if (card['revision'] == plan['revision'] and plan['action'] in card['actions'] and
                            plan['created'] <= team.now() < min(plan['expires'],plan['until'])):
                        if plan['action'] == 'revoke':
                            receipt = _apply(team, state, body, caller, entry, plan, card, proof)
                        else:
                            with _write_gate(body['project'], proof['gate']):
                                require(team.now() < min(plan['expires'], plan['until']), CHANGED)
                                receipt = _apply(team, state, body, caller, entry, plan, card, proof)
                except terminal.UNAVAILABLE:
                    receipt['result'] = CHANGED
            entry.setdefault('history', []).append(receipt)
            return receipt
        card, proof = _observe(team, state, body, caller, entry)
        if phase == 'inspect':
            return card
        require(card['revision'] == body['revision'], CHANGED)
        if phase == 'focus':
            require(proof['surface'] and not body.get('runID'), terminal.MANUAL)
            row = relay.Journal(relay.ROOT/'sessions.sqlite3').handoff(key)
            scope = relay.read(relay.ROOT/row['session']/'scope.json')
            terminal.observe(scope, terminal.processes(), focus=proof['surface']['identity'])
            return card
        action = body['action']
        require(phase == 'plan' and action in card['actions'], CHANGED)
        target = None
        if action == 'transfer':
            target = next((t for t in card['targets'] if t['id'] == body.get('target')), None)
            require(target, CHANGED)
        now = team.now()
        until = now + (3600 if action == 'watch' else 600)
        if action != 'revoke' and card['until']:
            until = min(until, card['until'])
        require(now < until, CHANGED)
        plan = dict(id=secrets.token_hex(16), action=action, created=now, expires=min(until,now+60),
                    revision=card['revision'], until=until, target=target, scope=SCOPES[action])
        state.setdefault('handoffs', {})[key] = entry
        for request, old in list(entry.get('plans', {}).items()):
            if old['expires'] <= now:
                entry.setdefault('history', []).append(dict(id=request, action=old['action'], at=now,
                    epoch=entry.get('epoch',0), pending=False, result='승인 만료 · 적용하지 않음'))
                del entry['plans'][request]
        entry.setdefault('plans', {})
        entry['plans'][plan['id']] = dict(plan, caller=caller, project=digest(body['project'],body.get('runID','')))
        return plan


def after_exit(db, sid, scope, baseline):
    """Opt-in only: called after OMP and its private transcript context have exited."""
    import team_run as team
    key = scope['execution']
    try:
        if not (team.ROOT/'team.sqlite').is_file() or scope.get('owner') != os.getpid() or not os.isatty(0):
            return
        with team.transaction() as state:
            watch = state.get('handoffs', {}).get(key, {}).get('watch')
            if not watch or state['stopped'] or watch['expires'] <= team.now() or watch['head'] != baseline['head']:
                return
        row = db.handoff(key)
        require(row['session'] == sid and row['state'] == 'completed' and not row['unsafe'] and not row['external'] and
                all(agent['stage'] == 'closed_success' for agent in row['agents']), CHANGED)

        def check(state, entry, releasing):
            caller = watch['caller']
            require(terminal.birth(caller['pid']) == caller['birth'] and _gate(scope['project']) == watch['gate'], CHANGED)
            surface = terminal.observe(scope, terminal.processes(), idle=True)
            require(surface['identity'] == watch['surface'], CHANGED)
            if releasing:
                pending = entry['pending']
                body = dict(taskID=key, project=scope['project'])
                card, proof = _observe(team, state, body, caller, dict(entry, pending=None))
                require('release' in card['actions'] and proof['source'] == pending['source'] and
                        entry['before']['surface'] == surface == proof['surface'] and
                        entry['before']['neighbors'] == proof['neighbors'], CHANGED)
                with _write_gate(scope['project'], watch['gate']):
                    require(terminal.observe(scope, terminal.processes(), idle=True) == surface and
                            terminal.birth(caller['pid']) == caller['birth'] and
                            team.now() < min(pending['expires'], entry['until'], entry['owner']['until']), CHANGED)
        terminal.hold(team, scope, watch, check)
    except terminal.UNAVAILABLE:
        return
