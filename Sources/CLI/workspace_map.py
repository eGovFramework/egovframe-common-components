"""Device-local Herdr observations. Only explicit board splitting can start a new pane."""
from collections import Counter, defaultdict
import hashlib
import json
import os
import socket
import stat

import portfolio
from workbench import require

CHANGED = 'Herdr 세션 또는 창이 변경되었습니다. 새로고침 후 다시 선택하세요.'


def digest(*values):
    return hashlib.sha256(json.dumps(values,sort_keys=True).encode()).hexdigest()


def identity(path):
    info = os.lstat(path)
    return [info.st_dev,info.st_ino,getattr(info,'st_birthtime',None)]


def incarnation(path):
    info = os.lstat(path)
    require(stat.S_ISSOCK(info.st_mode) and info.st_uid==os.getuid(),CHANGED)
    return digest(path,info.st_dev,info.st_ino,info.st_ctime_ns,getattr(info,'st_birthtime',None))


def rpc(path,stamp,method,params,*,timeout=3):
    require(method in ('session.snapshot','pane.process_info','workspace.focus','agent.focus'),CHANGED)
    return _request(path,stamp,method,params,timeout)


def _request(path,stamp,method,params,timeout=3):
    # Pin the server before sending. Never resolve a session name again for a focus operation.
    with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        require(incarnation(path)==stamp,CHANGED)
        sock.connect(path)
        require(incarnation(path)==stamp,CHANGED)
        request = dict(id='maru',method=method,params=params)
        sock.sendall(json.dumps(request).encode()+b'\n')
        with sock.makefile('rb') as stream:
            response = json.loads(stream.readline(16*1024*1024))
        require(isinstance(response,dict) and response.get('id')=='maru',CHANGED)
        if method=='agent.get' and isinstance(response.get('error'),dict) and response['error'].get('code')=='agent_not_found':
            return {'agent':None}
        require('result' in response,CHANGED)
        return response['result']


def report_activity(pid,kind,sequence,state,display,children):
    """Only the agent's own observer may report busy. Herdr decides when input is safe."""
    path = os.environ.get('HERDR_SOCKET_PATH','')
    pane = os.environ.get('HERDR_PANE_ID','')
    if (os.environ.get('HERDR_ENV')!='1' or not pane or not os.path.isabs(path)
            or pid<=1 or pid!=os.getppid() or kind not in ('omp','claude')
            or state not in ('working','blocked','idle')):
        return
    stamp = incarnation(path)

    def call(method,params):
        return _request(path,stamp,method,params,timeout=0.2)

    # A native integration may own lifecycle state or just a restore session.
    # Neither belongs to this observer. Keep counters separate from lifecycle.
    foreign = False
    if state!='idle':
        agent = call('agent.get',dict(target=pane))['agent']
        if agent is not None:
            if not isinstance(agent,dict) or agent.get('pane_id')!=pane or agent.get('agent')!=kind:
                return
            foreign = agent.get('screen_detection_skipped') or agent.get('agent_session') is not None
    info = call('pane.process_info',dict(pane_id=pane))['process_info']
    if (info.get('pane_id')!=pane or info.get('foreground_process_group_id')!=pid
            or info.get('shell_pid')==pid or os.getppid()!=pid):
        return
    # Headless agents can emit hooks before Herdr detects their screen. Only
    # claim an unassigned pane for the actual foreground executable, not argv.
    if state!='idle' and agent is None and not any(
            p.get('pid')==pid and p.get('name')==kind for p in info.get('foreground_processes',[])):
        return
    params = dict(pane_id=pane,source='maru:activity',agent=kind,seq=sequence)
    if state=='idle':
        # Release is source- and sequence-checked by Herdr. Never report idle,
        # clear another hook's authority, or assert readiness for a mobile prompt.
        call('pane.release_agent',params)
    elif not foreign:
        call('pane.report_agent',dict(params,state=state))
    metadata = dict(params,tokens={'maru_children':str(children) if children else None})
    if display:
        metadata.update(display_agent=display,ttl_ms=300000)
    else:
        metadata.update(clear_display_agent=True)
    call('pane.report_metadata',metadata)
    return True


def split_board(direction):
    """Only from a foreground Herdr shell, and only into a fresh sibling in its own tab."""
    from pathlib import Path
    socket = os.environ.get('HERDR_SOCKET_PATH','')
    source = os.environ.get('HERDR_PANE_ID','')
    tab = os.environ.get('HERDR_TAB_ID','')
    require(direction in ('right','down') and source and tab and os.environ.get('HERDR_ENV')=='1'
            and os.path.isabs(socket) and os.isatty(0),'Herdr 탭의 셸에서 maru agents split [right|down]을 실행하세요.')
    stamp,snap = inspect_session(socket)
    panes = snap['panes']
    origin = next((p for p in panes if p['pane_id']==source and p['tab_id']==tab),None)
    require(origin and origin['terminal_id'],CHANGED)
    info = rpc(socket,stamp,'pane.process_info',dict(pane_id=source))['process_info']
    require(info['pane_id']==source and info.get('foreground_process_group_id')==os.getpgrp()==os.tcgetpgrp(0),CHANGED)
    root = os.getcwd()
    script = str(Path(__file__).resolve().with_name('agent_board.py'))
    # pane.split uses target_pane_id; pane_id silently splits the focused pane instead.
    created = _request(socket,stamp,'pane.split',dict(target_pane_id=source,direction=direction,cwd=root,
                       env=dict(MARU_BOARD_SCRIPT=script,MARU_BOARD_ROOT=root),
                       focus=snap.get('focused_pane_id')==source))['pane']
    target = created['pane_id']
    require(target and created['tab_id']==tab and created['workspace_id']==origin['workspace_id']
            and created['terminal_id'] and not created.get('agent')
            and all(target!=p['pane_id'] and created['terminal_id']!=p['terminal_id'] for p in panes),CHANGED)
    # No caller text, filenames or prompts are interpolated into shell input. exec makes q
    # close only the view's own pane, without a pane.close on a potentially recycled ID.
    _request(socket,stamp,'pane.send_input',dict(pane_id=target,keys=['enter'],
             text='exec /usr/bin/python3 -I -B "$MARU_BOARD_SCRIPT" watch "$MARU_BOARD_ROOT"'))


def inspect_session(path):
    stamp = incarnation(path)
    snapshot = rpc(path,stamp,'session.snapshot',{})['snapshot']
    require(all(isinstance(snapshot[k],list) for k in ('workspaces','panes','agents'))
            and incarnation(path)==stamp,CHANGED)
    return stamp,snapshot


def canonical(path):
    if not path or not os.path.isabs(path):
        return ''
    return portfolio.path_key(os.path.realpath(path))


def matches(snapshot,roots):
    """Return every workspace, including ambiguous and unregistered candidates."""
    panes = defaultdict(list)
    for pane in snapshot['panes']:
        panes[pane['workspace_id']].append(pane)
    for space in snapshot['workspaces']:
        wid = space['workspace_id']
        token = (space.get('tokens') or {}).get('maru_project','')
        windows = panes[wid]
        paths = sorted({canonical(p.get(k)) for p in windows for k in ('cwd','foreground_cwd')} - {''})
        candidates = {roots[p]['id'] for p in paths if p in roots}
        if token:
            candidates.add(token)
        if candidates:
            # A nested directory cannot establish an association, but it can contradict one.
            for path in paths:
                while path not in roots and path!=os.path.dirname(path):
                    path = os.path.dirname(path)
                if path in roots:
                    candidates.add(roots[path]['id'])
        owner = next(iter(candidates)) if len(candidates)==1 else ''
        reason = '충돌' if len(candidates)>1 else '프로젝트 토큰' if token else '경로' if owner else '미연결'
        yield space,windows,paths,owner,reason


def automatic(snapshot,roots):
    # Legacy launch/chat policy does not consult display-only manual links.
    mapping = {}
    for space,_,_,owner,reason in matches(snapshot,roots):
        if owner:
            wid = space['workspace_id']
            if owner not in mapping or reason=='프로젝트 토큰' and not mapping[owner][1]:
                mapping[owner] = wid,reason=='프로젝트 토큰'
    return {owner:value[0] for owner,value in mapping.items()}


def describe(name,stamp,snapshot,projects,roots,links,managed,verify,*,returned_to_shell=None):
    agents = defaultdict(list)
    names = Counter(a.get('name') for a in snapshot['agents'])
    terminals = Counter(a['terminal_id'] for a in snapshot['agents'])
    seen = set()
    for agent in snapshot['agents']:
        terminal = agent['terminal_id']
        if agent.get('agent') and terminal not in seen:
            seen.add(terminal)
            if not returned_to_shell or not returned_to_shell(agent):
                agents[agent['workspace_id']].append(agent)
    rows = []
    for space,panes,paths,owner,reason in matches(snapshot,roots):
        wid = space['workspace_id']
        key = digest(name,wid)
        windows = sorted((p.get('pane_id',''),p.get('terminal_id',''),p.get('tab_id','')) for p in panes)
        token = (space.get('tokens') or {}).get('maru_project')
        registered = [p for p in paths if p in roots]
        try:
            identities = [identity(p) for p in registered]
            if owner in projects:
                identities.append(identity(projects[owner]['path']))
        except OSError:
            owner,reason,identities = '','경로 확인 필요',[]
        revision = digest(stamp,key,windows,paths,token,identities)
        manual = links.get(key)
        if manual:
            row = projects.get(manual['project'])
            try:
                valid = row and manual['revision']==revision and identity(row['path'])==manual['identity']
            except OSError:
                valid = False
            owner,reason = (manual['project'],'수동') if valid else ('','재확인 필요')
        elif owner and owner not in projects:
            owner,reason = '','알 수 없는 토큰'
        ticket = digest(revision,owner,reason,manual)
        result = dict(id=key,session=name,workspace=wid,label=space.get('label') or wid,
                      project=owner,reason=reason,paths=paths,managed=managed,ticket=ticket,revision=revision,
                      registered=[p for p in registered if roots[p]['id']==owner],
                      manual=manual['project'] if manual else '',agents=[])
        for agent in agents[wid]:
            terminal = agent['terminal_id']
            label = agent.get('name') or str(terminal)
            entry = dict(id=str(terminal),name=label,kind=agent['agent'],state=agent['agent_status'],
                         model='',ticket='')
            pane = (agent.get('pane_id'),terminal,agent.get('tab_id'))
            if (managed and owner and names[label]==1 and terminals[terminal]==1 and windows.count(pane)==1):
                record = verify(agent,projects[owner])
                if record:
                    entry.update(model=record.get('model') or '',ticket=digest(ticket,pane,label,record))
            result['agents'].append(entry)
        rows.append(result)
    return rows
