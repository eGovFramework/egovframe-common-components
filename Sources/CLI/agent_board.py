"""Project-level view over local tool events, managed runs and real Herdr terminals."""
from collections import Counter, defaultdict
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys

BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE))
import agent_activity as activity
import workbench as w

ERRORS = (OSError, ValueError, KeyError, TypeError, sqlite3.Error, subprocess.SubprocessError)
TOOLS = {'grep':'search','glob':'search','find':'search','ast_edit':'edit','bash':'command',
         'task':'delegate','todo':'work','eval':'command'}
RELAY = {'approved':'실행 승인', 'ready':'입력 대기', 'working':'응답 준비', 'tool':'도구 사용',
         'question':'확인 요청', 'delegating':'작업 위임', 'retry':'모델 전환', 'answered':'응답 종료',
         'reported':'종료 보고', 'success':'성공 보고', 'refused':'요청 거절', 'unverified':'결과 미확인',
         'failed':'실패', 'disconnected':'연결 끊김'}


def _sidebar(pid, update):
    """Reflect the whole run on its foreground pane, not just the last worker."""
    import workspace_map as mapping
    kind,count,blocked,sequence,ended,state = update
    display = None
    if count and not ended:
        name = 'OMP' if kind=='omp' else 'Claude'
        display = f'{name} · 하위 {count}' + (f' · 확인 {blocked}' if blocked else '')
    return mapping.report_activity(pid,kind,sequence,'idle' if ended else state,display,0 if ended else count)


def record(project, pid, event, birth=None):
    if type(pid) is not int or pid<=1 or not isinstance(event,dict):
        return
    birth = birth or activity.births([pid]).get(pid)
    if not birth:
        return
    report = activity.append(project,pid,birth,event)
    if report:
        ticket,update = report
        try:
            if _sidebar(pid,update):
                activity.published(*ticket)
        except ERRORS:
            pass  # A failed sidebar update must never block the agent.


def _stream(pid):
    w.require(pid==os.getppid() and pid>1,'실행 프로세스를 확인하세요.')
    project = os.getcwd()
    birth = activity.births([pid]).get(pid)
    if not birth:
        return
    for line in sys.stdin.buffer:
        if len(line)>8192:
            continue
        try:
            event = json.loads(line)
        except (ValueError, RecursionError):
            continue
        try:
            record(project,pid,event,birth)
        except ERRORS:
            continue  # An observer cannot fail a tool call or echo its contents.


def _label(stage):
    return RELAY.get(stage.removeprefix('closed_'),'전환 대기' if stage.startswith('pending_') else '미확인')


def _managed(runs):
    for run in runs:
        for a in run['agents']:
            status,stage = a['status'],a['stage']
            state = {'success':'done','refused':'failed','reported':'unknown','disconnected':'interrupted',
                     'unverified':'unknown'}.get(status,status)
            if stage=='question' and state=='waiting':
                state = 'blocked'
            tool = a.get('tool','')
            label = _label(status if status=='disconnected' else stage)
            if stage=='tool' and state=='running':
                label = activity.STAGES.get(TOOLS.get(tool,tool),label)
            yield dict(id=a['assignment'],parent='' if a['assignment']==run['id'] else run['id'],
                       kind='omp',role=a['role'],model=a['model'],run=run['id'],title=a.get('title',''),
                       stage=label,state=state,file=a.get('file',''),editing=a.get('editing',False),
                       active=run['active'] and state in activity.ACTIVE,focusable=run['focusable'],
                       started=a['started'],updated=a['updated'],
                       steps=[dict(at=s['at'],label=_label(s['stage'])) for s in a['steps']],
                       **{k:a[k] for k in ('input','output','cost') if k in a})


def _link(run, members):
    # Repair only the display graph. A surviving worker is never a launch receipt.
    root = run if run in members and members[run]['role']=='lead' else ''
    linked = set()
    if root:
        members[root]['parent'] = ''
        linked.add(root)
    for key in members:
        if key in linked:
            continue
        path = set()
        while key not in linked:
            path.add(key)
            row = members[key]
            key = row['parent']
            if not key or key not in members or key in path:
                row['parent'] = root
                break
        linked.update(path)


def _tree(rows, managed=()):
    from workspace_map import digest
    writers,ids = Counter(),Counter()
    groups = defaultdict(dict)
    for source,records in (('local',rows),('managed',managed)):
        for row in records:
            groups[source,row['run']][row['id']] = row
            ids[row['id']] += 1
            if row.get('editing') and row['file']:
                writers[activity.file_key(row['file'])] += 1
    children = defaultdict(list)
    for (source,run),members in groups.items():
        _link(run,members)
        # Both clients and focus handles use bare IDs, even for reused worker IDs.
        for key,row in members.items():
            if not key or ids[key]>1:
                row['id'] = digest('activity-row',source,run,key)
        for row in members.values():
            if row['parent']:
                row['parent'] = members[row['parent']]['id']
            row['conflict'] = bool(row.pop('editing',False) and writers[activity.file_key(row['file'])]>1)
            row.pop('pid',None)
            children[row['parent']].append(row)
    result = []
    pending = sorted(children.pop('',()),key=lambda r:(r['active'],r['started']))
    while pending:
        row = pending.pop()
        result.append(row)
        pending.extend(reversed(children.pop(row['id'],())))
    return result


def _collect(project, observed=None):
    import agent_panes
    import relay
    from workspace_map import CHANGED, digest
    w.require(Path(project).is_absolute() and Path(project).is_dir() and
              Path(project).resolve()==Path(project) and Path(project) not in (w.HOME,Path('/')), CHANGED)
    panes,issues = agent_panes.observe(project) if observed is None else observed
    runs = []
    if (relay.ROOT/'sessions.sqlite3').is_file():
        import portfolio, sprint_guard
        try:
            if portfolio.personal_project(Path(project)):
                runs = sprint_guard.main('timeline',dict(project=project))
        except ERRORS:
            issues.append('관리형 실행 영수증을 확인하지 못했습니다.')
    try:
        rows = activity.rows(project)
    except ERRORS:
        issues.append('로컬 활동 기록을 읽지 못했습니다.')
        rows = []
    # Attach the independently verified focus ticket only to the live process, never by title.
    owners = Counter((p['pid'],p['kind']) for p in panes if p['pid'])
    by_owner = {(p['pid'],p['kind']):p for p in panes if owners[p['pid'],p['kind']]==1}
    covered = set()
    attached = {(r['run'],r['pid'],r['kind']):by_owner[r['pid'],r['kind']] for r in rows
                if r['id']==r['run'] and r['role']=='lead' and not r['parent'] and r['active']
                and (r['pid'],r['kind']) in by_owner}
    for r in rows:
        pane = attached.get((r['run'],r['pid'],r['kind']))
        if not pane:
            continue
        covered.add(pane['id'])
        if pane['focusable']:
            # Bind displayed handles (including children) to this exact server and terminal.
            for key in ('id','run','parent'):
                if r[key]:
                    r[key] = digest('activity',pane['id'],r[key])
            r['_target'] = ('pane',pane['id'])
            r.update(focusable=True,terminal=pane['terminal'])
        if r['id']==r['run'] and pane['state']=='blocked':
            r.update(state='blocked',stage='확인 요청')
    for p in panes:
        if p['id'] not in covered:
            if p['focusable']:
                p['_target'] = ('pane',p['id'])
            rows.append(p)
    managed = list(_managed(runs))
    for r in managed:
        if r['focusable']:
            r['_target'] = ('run',r['run'])
    rows = _tree(rows,managed)
    targets = {r['id']:r.pop('_target') for r in rows if '_target' in r}
    return dict(rows=rows,issues=issues,runs=runs),targets


def snapshot(project, *, observed=None):
    return _collect(project, observed)[0]


def focus(project, identifier):
    import agent_panes, sprint_guard
    from workspace_map import CHANGED
    target = _collect(project)[1].get(identifier)
    w.require(target,CHANGED)
    mode, key = target
    if mode=='run':
        return sprint_guard.main('focus-run',dict(project=project,execution=key))
    return agent_panes.focus(project,key)


def command(args):
    if args and args[0]=='split' and len(args)<=2:
        import workspace_map
        return workspace_map.split_board(args[1] if len(args)==2 else 'right')
    if len(args)==2 and args[0]=='stream':
        return _stream(int(args[1]))
    if len(args)==3 and args[0]=='focus':
        return focus(args[1],args[2])
    if not args or len(args)<=2 and args[0] in ('watch','list','clear'):
        project = str(Path(args[1] if len(args)==2 else os.getcwd()).resolve(strict=True))
        if args and args[0]=='list':
            return snapshot(project)
        if args and args[0]=='clear':
            activity.rows(project,clear=True)
            return dict(ok=True)
        import agent_watch
        return agent_watch.watch(project,snapshot,focus)
    raise ValueError('maru agents [watch|list|clear] [프로젝트 경로] | split [right|down] | focus <프로젝트 경로> <실행 ID>')


if __name__=='__main__':
    try:
        result = command(sys.argv[1:])
        if result is not None:
            print(json.dumps(result,ensure_ascii=False,allow_nan=False))
    except (ValueError,RuntimeError) as error:
        sys.exit(str(error))
    except (OSError,sqlite3.Error,subprocess.SubprocessError,KeyError,TypeError):
        sys.exit('프로젝트와 실행 기록 접근 권한을 확인하세요.')
