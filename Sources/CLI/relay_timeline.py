"""Local projections of verified relay events; never inspect terminal contents."""
import fcntl
import os
from pathlib import Path
import re
import subprocess
import time

import relay
from workbench import require


def observation(folder, session, event, reply):
    kind = event['event']
    if kind == 'subagent':
        return  # A definition is not a running child.
    if kind == 'memo':
        return 'memo', 'lead', session['model'], None
    parent, assignment = event['parent'], event['assignment']
    role = reply.get('role',event.get('role','lead'))
    if assignment == parent:
        require(role == 'lead', '총괄 실행을 확인하세요.')
        model = reply.get('model',session['model'])
    else:
        bindings = relay.read(folder/'delegations.json')
        bound = bindings.get(assignment)
        require(bound and bound.get('runtime') and role == bound['role'] and role != 'lead' and
                event.get('agent',assignment) == assignment, '승인된 위임을 확인하세요.')
        model = bound['model']
    retry = event.get('retryReason')
    if kind in ('record','rejected') and event.get('provider','')+'/'+event.get('model','') != model:
        # A fallback check may have already rebound this child while the old
        # provider was finishing its usage record.
        require(retry, '실행과 응답 모델이 다릅니다.')
        return
    if 'blocked' in reply or event.get('blocked'):
        stage = 'failed'
    elif (kind in ('record','rejected') and not event.get('outcome') and
          retry in ('limit','network','unsupported','acp429') and
          (assignment == parent or bound['remaining'])):
        stage = 'pending_' + ('acp429' if reply.get('acpThrottled') else retry)
    elif kind == 'rejected':
        stage = 'failed'
    elif kind in ('finish','record') and event.get('outcome'):
        stage = ('closed_' if kind == 'finish' else '') + event['outcome']
    elif kind == 'finish':
        stage = 'reported' if event.get('state') == 'completed' else 'disconnected'
    elif kind == 'record':
        stage = ('answered' if event.get('done') is True else
                 'working' if event.get('summary') == '도구 작업 진행 중' else 'failed')
    elif kind == 'tool' and event.get('phase') == 'before':
        stage = {'ask':'question','task':'delegating'}.get(event.get('name'),'tool')
    elif kind == 'tool' and event.get('phase') == 'failed':
        stage = 'failed'
    elif kind == 'check' and event.get('fallbackFrom'):
        stage = 'retry'
    elif kind == 'check' and not event.get('definition'):
        return
    else:
        stage = {'start':'ready','failure':'retry'}.get(kind,'working')
    return stage, role, model, _metrics(kind,event,stage)


def _metrics(kind, event, stage):
    """Raw reported deltas; the journal validates every field before storing."""
    if kind == 'turn':
        return dict(title=event.get('goal'))
    if kind == 'record':
        return dict(title=event.get('goal'),input=event.get('input'),output=event.get('output'),
                    cost=event.get('estimated'))
    if kind == 'tool':
        before = event.get('phase') == 'before' and stage != 'failed'
        return dict(tool=event.get('name'),editing=before,**({'file':event.get('ref')} if before else {}))


def active(folder):
    with os.fdopen(os.open(folder/'active',os.O_RDONLY | os.O_NOFOLLOW)) as handle:
        try:
            fcntl.flock(handle,fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        return False


def _closed(stage):
    return stage.startswith('closed_') or stage in ('reported','disconnected')


def _lead(run):
    # A surviving worker is still displayable, but cannot stand in for the launch receipt.
    first = run['agents'][0]
    return first if first['assignment'] == run['id'] and first['role'] == 'lead' else None


def _live(run, project, agents):
    import ops
    if not _lead(run):
        return None
    folder = relay.ROOT/run['session']
    try:
        if folder.resolve() != folder or not active(folder):
            return None
        scope = relay.read(folder/'scope.json')
        if (scope.get('execution') != run['id'] or scope.get('terminal') != run['terminal'] or
                scope.get('project') != project or scope.get('identity') != [run['device'],run['inode']]):
            return None
        relay.personal()
        prefs = relay.permissions.load()
        if (scope['policy'] != ops.digest(relay.settings()) or
                scope['permission'] != relay.permissions.effective(project,prefs) or
                (scope.get('predictions') and not relay.permissions.predictions_enabled(prefs))):
            return None
        permitted = relay.model_access.checker('collaboration')
        if not all(a['model'] in scope['allowed'] and permitted(a['model']) for a in agents
                   if not _closed(a['stage'])):
            return None
        return scope
    except (OSError,ValueError,KeyError,TypeError):
        return None


def _pending(run, lead):
    if not lead or lead['stage'] != 'approved' or time.time() >= lead['started'] + 90:
        return False
    # A consumed approval is not a launch in progress, even during its TTL.
    folder = relay.ROOT/run['session']
    try:
        if folder.resolve() != folder:
            return False
        ticket = relay.read(folder/'ticket.json')
        return ticket['scope']['execution'] == run['id'] and ticket['expires'] >= time.time()
    except (OSError, ValueError, KeyError, TypeError):
        return False


def _has_tty(scope):
    return (scope is not None and type(scope.get('owner')) is int and scope['owner'] > 1 and
            bool(re.fullmatch('/dev/ttys[0-9]+',scope.get('tty',''))))


def timeline(db, project):
    info = Path(project).stat()
    result = []
    for run in db.timeline(project):
        if (run['device'],run['inode']) != (info.st_dev,info.st_ino):
            continue
        agents = run['agents']
        lead = _lead(run)
        scope = None if not lead or _closed(lead['stage']) else _live(run,project,agents)
        pending = scope is None and _pending(run, lead)
        for agent in agents:
            stage = agent['stage']
            if stage.startswith('closed_'):
                agent['status'] = stage.removeprefix('closed_')
            elif stage in ('reported','failed','disconnected','refused','unverified'):
                agent['status'] = stage
            elif stage.startswith('pending_') and time.time() - agent['updated'] > 60:
                agent.update(stage='failed',status='failed')
            elif scope is None:
                agent['status'] = 'unknown' if pending else 'disconnected'
            elif stage in ('question','ready','answered','success'):
                agent['status'] = 'waiting'
            else:
                agent['status'] = 'running'
            if 'editing' in agent:
                agent['editing'] &= agent['status'] == 'running'
        result.append(dict(id=run['id'],terminal=run['terminal'],agents=agents,
                           active=scope is not None or pending,focusable=_has_tty(scope)))
    return result


# Use the controlling tty, not the project, title, PID alone, or the frontmost tab.
# Never launch a terminal or open a new window when the receipt is stale.
_FOCUS = {
    'terminal': '''if application "Terminal" is not running then error
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is targetTTY then
                        set selected tab of w to t
                        set index of w to 1
                        activate
                        return "focused"
                    end if
                end repeat
            end repeat
        end tell''',
    'ghostty': '''if application "Ghostty" is not running then error
        tell application "Ghostty"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with pane in terminals of t
                        if tty of pane is targetTTY then
                            focus pane
                            return "focused"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell''',
}


def focus(db, project, execution):
    issue = '승인된 터미널이 연결되지 않았습니다. 실행 및 자동화 권한을 확인하세요.'
    info = Path(project).stat()
    run = next((r for r in db.timeline(project) if r['id'] == execution),None)
    require(run and (run['device'],run['inode']) == (info.st_dev,info.st_ino) and
            not _closed(run['agents'][0]['stage']),issue)
    scope = _live(run,project,run['agents'])
    require(_has_tty(scope) and run['terminal'] in _FOCUS,issue)
    owner = subprocess.run(['/bin/ps','-p',str(scope['owner']),'-o','tty='],capture_output=True,text=True,timeout=2)
    require(not owner.returncode and '/dev/'+owner.stdout.strip() == scope['tty'] and
            _live(run,project,run['agents']) == scope,issue)
    script = 'on run argv\nset targetTTY to item 1 of argv\n' + _FOCUS[run['terminal']] + '\nend run'
    result = subprocess.run(['/usr/bin/osascript','-e',script,scope['tty']],capture_output=True,text=True,timeout=8)
    require(not result.returncode and result.stdout.strip() == 'focused',issue)
    return {'ok':True}
