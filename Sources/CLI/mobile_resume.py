"""Local-only mobile leases and delivery receipts. Never store credentials or messages."""
from contextlib import contextmanager
import fcntl
import os
import secrets
import time

import herdr_spaces as spaces
import relay
from workbench import require
from workspace_map import digest, identity


CHANGED = '연결·권한 또는 작업이 변경되었습니다. 새로고침 후 다시 확인하세요.'
PENDING = ('processing', 'opening', 'uncertain')
ACTIONS = ('resume', 'prompt', 'start', 'enable', 'disable')
_active_share = ''


def _valid_row(row, timestamp, fields):
    return (isinstance(row, dict) and type(row.get(timestamp)) is int and 0 <= row[timestamp] < 2**53
            and all(isinstance(row.get(key), str) and row[key].isprintable() for key in fields))


def _read():
    file = spaces.ROOT / 'mobile.json'
    require(file.resolve() == file, CHANGED)
    if not file.exists():
        return dict(generation='none', share='', devices={}, receipts={})
    info = file.stat()
    require(info.st_uid == os.getuid() and not info.st_mode & 0o077, CHANGED)
    state = relay.read(file)
    require(isinstance(state, dict) and isinstance(state.get('share'), str)
            and isinstance(state.get('generation'), str) and isinstance(state.get('devices'), dict)
            and isinstance(state.get('receipts'), dict)
            and all(_valid_row(d, 'expires', ('binding', 'code')) and d['binding'] and d['code']
                    and d.get('scope') in ('pending', 'status', 'chat') for d in state['devices'].values())
            and all(_valid_row(r, 'at', ('device', 'task', 'project', 'agent')) and r['device'] and r['task']
                    and r.get('action') in ACTIONS and r.get('status') in
                    (*PENDING, 'sent', 'not_sent', 'selected', 'opened', 'checked', 'expired')
                    for r in state['receipts'].values()), CHANGED)
    if state['share'] and not _serving(state):
        # A hard exit has no finalizer. Project this as a stopped generation
        # without writing on a read or calling an unfinished operation again.
        state['generation'] += '-stopped'
        _invalidate(state, '')
    return state


def barrier():
    state = _read()
    return dict(active=bool(state['share']), generation=state['generation'],
                pending=any(r['status'] in PENDING for r in state['receipts'].values()))


@contextmanager
def _update(share=None):
    root = spaces.ROOT
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(root.resolve() == root and root.stat().st_uid == os.getuid(), CHANGED)
    with relay.lock(root / 'mobile.lock', True):
        state = _read()
        if share is not None:
            require(share and state['share'] == share, CHANGED)
        yield state
        state['generation'] = secrets.token_hex(16)
        relay.store(root / 'mobile.json', state)


@contextmanager
def serving(share):
    root = spaces.ROOT
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(root.resolve() == root and root.stat().st_uid == os.getuid(), CHANGED)
    with relay.lock(root / 'mobile-owner.lock'):
        reset(share)
        try:
            yield
        finally:
            reset(share, stop=True)


def _serving(state):
    if state['share'] == _active_share:
        return True
    # A killed server cannot grant access through a stale pairing file.
    with os.fdopen(os.open(spaces.ROOT / 'mobile-owner.lock', os.O_RDONLY | os.O_NOFOLLOW), 'r') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def _invalidate(state, share):
    state.update(share=share, devices={})
    for row in state['receipts'].values():
        if row['status'] in ('processing', 'opening'):
            row['status'] = 'uncertain'
        elif row['status'] == 'selected':
            row['status'] = 'expired'


def reset(share, *, stop=False):
    global _active_share
    with _update(share if stop else None) as state:
        _invalidate(state, '' if stop else share)
    _active_share = state['share']


def pair(share, device, binding):
    with _update(share) as state:
        now = int(time.time())
        devices = state['devices']
        for key in list(devices):
            if devices[key]['expires'] <= now:
                del devices[key]
        require(len(devices) < 16, '연결 대기 기기가 많습니다. Mac에서 확인하세요.')
        codes = {d['code'] for d in devices.values()}
        code = secrets.token_hex(4).upper()
        require(code not in codes, CHANGED)
        devices[device] = dict(code=code, binding=binding, scope='pending', expires=now + 120)
        return code


def _device(state, device, binding=None):
    row = state['devices'].get(device)
    require(state['share'] and row and row['expires'] > time.time()
            and (binding is None or binding == row['binding']), CHANGED)
    return row


def access(share, device, binding):
    state = _read()
    require(share and state['share'] == share, CHANGED)
    return _device(state, device, binding)['scope']


def revoke(device, share=None):
    with _update(share) as state:
        require(device in state['devices'], CHANGED)
        del state['devices'][device]
        for row in state['receipts'].values():
            if row['device'] == device and row['status'] == 'selected':
                row['status'] = 'expired'


def targets(snapshot):
    """Intersect the personal launch list with independently verified focus tickets."""
    if not snapshot['online'] or spaces.SESSION in snapshot.get('failed', ()):
        return {}
    verified = {(s['project'], s['workspace'], a['name']): (s['id'], a['ticket'])
                for s in snapshot['spaces'] if s['managed'] and s['session'] == spaces.SESSION
                for a in s['agents'] if a['ticket']}
    found = {}
    for p in snapshot['projects']:
        if p['group'] != 'personal' or not p['personalAllowed']:
            continue
        for a in p['agents']:
            destination = verified.get((p['id'], p['space'], a['id']))
            if destination:
                key, ticket = destination
                task = digest(p['id'], a['id'], ticket)[:32]
                state = a['state'] if a['state'] in ('idle', 'done', 'working', 'blocked') else 'unknown'
                found[task] = dict(project=p['id'], agent=a['id'], state=state, key=key, ticket=ticket)
    return found


def project_revision(project):
    return digest(project['id'], identity(project['path']), project['permission'], project['predictions'],
                  project['space'], project['running'], project['working'])


def begin(share, device, request, action, task, *, project='', agent=''):
    with _update(share) as state:
        scope = _device(state, device)['scope']
        require(scope == 'chat' or (scope == 'status' and action == 'resume'), CHANGED)
        rows = state['receipts']
        require(request not in rows and action in ACTIONS, CHANGED)
        require(not any(r['task'] == task and r['status'] in PENDING for r in rows.values()), CHANGED)
        if len(rows) >= 250:
            oldest = next((k for k, r in rows.items() if r['status'] not in PENDING and
                           (r['status'] != 'selected' or r['at'] + 300 <= time.time())), None)
            require(oldest, 'Mac에서 미확인 전송을 확인하세요.')
            del rows[oldest]
        now = int(time.time())
        rows[request] = dict(device=device, task=task, action=action, at=now, project=project, agent=agent,
                             status='selected' if action == 'resume' else 'processing')


def finish(request, status):
    with _update() as state:
        row = state['receipts'][request]
        require(row['status'] in ('processing', 'opening', 'uncertain'), CHANGED)
        row.update(status=status, at=int(time.time()))


def receipt(share, device, request):
    state = _read()
    require(state['share'] == share and _device(state, device)['scope'] != 'pending', CHANGED)
    row = state['receipts'].get(request)
    require(row and row['device'] == device, CHANGED)
    status = row['status']
    if status == 'selected' and row['at'] + 300 <= time.time():
        status = 'expired'
    return dict(request=request, delivery=status, checked=int(time.time()))


def _open(request):
    initial = _read()['receipts'].get(request)
    require(initial and initial['status'] == 'selected', CHANGED)
    task = targets(spaces.inventory()).get(initial['task'])
    require(task, CHANGED)
    with _update() as state:
        row = state['receipts'].get(request)
        require(row == initial and row['at'] + 300 > time.time(), CHANGED)
        _device(state, row['device'])
        row['status'] = 'opening'

    def check():
        current = _read()
        _device(current, row['device'])
        require(row['at'] + 300 > time.time() and current['receipts'].get(request) == row, CHANGED)

    try:
        # The CLI checks project identity, policy, server generation, process and pane again.
        spaces.select('focus-agent', task['project'], task['key'], task['ticket'], check=check)
    except (ValueError, OSError, RuntimeError, KeyError, TypeError):
        finish(request, 'uncertain')
        raise ValueError(CHANGED) from None
    finish(request, 'opened')
    return task


def command(args):
    opened = {}
    if len(args) == 3 and args[0] == 'allow' and args[2] in ('status', 'chat'):
        with _update() as state:
            row = _device(state, args[1])
            require(row['scope'] == 'pending', CHANGED)
            row.update(scope=args[2], expires=int(time.time()) + 8 * 3600)
    elif len(args) == 2 and args[0] == 'revoke':
        revoke(args[1])
    elif len(args) == 2 and args[0] == 'open':
        opened = _open(args[1])
    elif len(args) == 2 and args[0] == 'checked':
        with _update() as state:
            row = state['receipts'].get(args[1])
            require(row and row['status'] == 'uncertain', CHANGED)
            row['status'] = 'checked'
    else:
        require(args == ['list'], CHANGED)
    state = _read()
    now = time.time()
    devices = [dict(id=k, code=d['code'], scope=d['scope'], expires=d['expires'])
               for k, d in state['devices'].items() if d['expires'] > now]
    live = {d['id'] for d in devices}
    receipts = []
    for key, row in reversed(state['receipts'].items()):
        status = row['status']
        if status == 'selected' and (row['device'] not in live or row['at'] + 300 <= now):
            status = 'expired'
        if len(receipts) < 10 or status in (*PENDING, 'selected'):
            receipts.append(dict(id=key, task=row['task'][:8], action=row['action'], status=status, at=row['at'],
                                 project=row['project'], agent=row['agent']))
    return dict(project=opened.get('project',''), agent=opened.get('agent',''), devices=devices, receipts=receipts)
