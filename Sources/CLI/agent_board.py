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
    """Only annotate the owning foreground pane; never replace lifecycle state."""
    import workspace_map as mapping
    kind,count,blocked,sequence,ended = update
    socket = os.environ.get('HERDR_SOCKET_PATH','')
    pane = os.environ.get('HERDR_PANE_ID','')
    if not pane or not os.path.isabs(socket):
        return
    stamp = mapping.incarnation(socket)
    info = mapping.rpc(socket,stamp,'pane.process_info',dict(pane_id=pane),timeout=0.2)['process_info']
    if info.get('foreground_process_group_id')!=pid or info.get('shell_pid')==pid:
        return
    name = 'OMP' if kind=='omp' else 'Claude'
    suffix = f' · 하위 {count}' + (f' · 확인 {blocked}' if blocked else '')
    # An empty display_agent patch leaves the old name in Herdr 0.9.5.
    # Replace it with the base name briefly, then let native presentation resume.
    live = count and not ended
    mapping.rpc(socket,stamp,'pane.report_metadata',dict(
        pane_id=pane,source='maru:activity',agent=kind,seq=sequence,ttl_ms=300000 if live else 100,
        display_agent=name+suffix if live else name,
        tokens={'maru_children':str(count) if live else None}),timeout=0.2)


def record(project, pid, event, birth=None):
    if type(pid) is not int or pid<=1 or not isinstance(event,dict):
        return
    birth = birth or activity.births([pid]).get(pid)
    if not birth:
        return
    update = activity.append(project,pid,birth,event)
    if update:
        try:
            _sidebar(pid,update)
        except ERRORS:
            pass  # Display metadata is optional and must never block the agent.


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
            record(project,pid,json.loads(line),birth)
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


def _tree(rows):
    writers = Counter(activity.file_key(r['file']) for r in rows if r.get('editing') and r['file'])
    children = defaultdict(list)
    for row in rows:
        row['conflict'] = bool(row.pop('editing',False) and writers[activity.file_key(row['file'])]>1)
        row.pop('pid',None)
        children[row['parent']].append(row)
    result = []
    pending = sorted(children[''],key=lambda r:(r['active'],r['started']))
    while pending:
        row = pending.pop()
        result.append(row)
        pending.extend(reversed(children.get(row['id'],())))
    return result


def _collect(project):
    import agent_panes
    import relay
    from workspace_map import CHANGED, digest
    w.require(Path(project).is_absolute() and Path(project).is_dir() and
              Path(project).resolve()==Path(project) and Path(project) not in (w.HOME,Path('/')), CHANGED)
    panes,issues = agent_panes.observe(project)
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
    targets = {}
    covered = set()
    attached = {r['run']:by_owner[r['pid'],r['kind']] for r in rows
                if not r['parent'] and r['active'] and (r['pid'],r['kind']) in by_owner}
    for r in rows:
        pane = attached.get(r['run'])
        if not pane:
            continue
        covered.add(pane['id'])
        if pane['focusable']:
            # Bind displayed handles (including children) to this exact server and terminal.
            for key in ('id','run','parent'):
                if r[key]:
                    r[key] = digest('activity',pane['id'],r[key])
            targets[r['id']] = ('pane',pane['id'])
            r.update(focusable=True,terminal=pane['terminal'])
        if not r['parent'] and pane['state']=='blocked':
            r.update(state='blocked',stage='확인 요청')
    rows.extend(p for p in panes if p['id'] not in covered)
    for p in panes:
        if p['focusable'] and p['id'] not in covered:
            targets[p['id']] = ('pane',p['id'])
    for r in _managed(runs):
        if r['focusable']:
            targets[r['id']] = ('run',r['run'])
        rows.append(r)
    return dict(rows=_tree(rows),issues=issues,runs=runs),targets


def snapshot(project):
    return _collect(project)[0]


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
