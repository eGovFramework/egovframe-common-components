"""Private, bounded observations, never launch receipts or dialogue."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import time
import unicodedata

import session_permissions
import workbench as w

ACTIVE = ('running', 'waiting', 'blocked')
END = ('done', 'failed', 'interrupted')
STAGES = {'start':'시작', 'work':'작업 중', 'read':'파일 읽기', 'search':'검색', 'edit':'수정',
          'write':'작성', 'command':'명령 실행', 'ask':'확인 요청', 'delegate':'작업 위임',
          'review':'검토', 'test':'검증', 'wait':'입력 대기', 'finish':'응답 종료', 'error':'오류', 'stop':'종료',
          'refused':'위임 거절', 'denied':'승인 거부', 'delegation_error':'위임 실패'}
FAILURES = ('refused','denied','delegation_error')
ROLES = {'worker':'작업', 'scout':'조사', 'review':'검토'}
REDACT = re.compile(r'(?i)secret|token|credential|passwd|password|private|api.?key|bearer|gh[pousr]_|sk-|[a-z0-9_]{28,}')
SCHEMA = '''CREATE TABLE IF NOT EXISTS activity(
 project TEXT, run TEXT, id TEXT, parent TEXT, pid INTEGER, birth TEXT, kind TEXT, role TEXT,
 model TEXT, title TEXT, state TEXT, stage TEXT, file TEXT, started REAL, updated REAL,
 seq INTEGER, input INTEGER, output INTEGER, cost REAL, steps TEXT,
 PRIMARY KEY(project,run,id));'''


def key(project):
    return session_permissions._key(Path(project).resolve(strict=True))


def births(pids):
    if not pids:
        return {}
    # No command line, environment or terminal text. One read for all live roots.
    proc = subprocess.run(['/bin/ps', '-p', ','.join(str(p) for p in pids), '-o', 'pid=,lstart='],
                          env={'LC_ALL':'C'}, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=2, text=True)
    return {int(pid):start for pid, start in (line.split(None, 1) for line in proc.stdout.splitlines() if line.strip())}


@contextmanager
def database(write=False):
    directory = w.STATE.parent/'activity'
    path = directory/'agents.sqlite3'
    w.require(path.resolve()==path, '활동 기록 경로를 확인하세요.')
    if not write and not path.exists():
        yield None
        return
    if write:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    for item in (directory, path):
        if item.exists():
            info = item.stat()
            w.require(info.st_uid==os.getuid() and not info.st_mode & 0o077, '활동 기록 접근 권한을 확인하세요.')
    db = sqlite3.connect(path.as_uri()+('?mode=rwc' if write else '?mode=ro'), uri=True, timeout=2)
    try:
        db.row_factory = sqlite3.Row
        if write:
            db.execute('PRAGMA foreign_keys=ON')
            db.execute(SCHEMA)
            # Keep the per-agent high-water mark independent of both seq and
            # the bounded display history. It expires with the activity row.
            db.execute('''CREATE TABLE IF NOT EXISTS activity_clock(
                project TEXT, run TEXT, id TEXT, sequence INTEGER, PRIMARY KEY(project,run,id),
                FOREIGN KEY(project,run,id) REFERENCES activity(project,run,id) ON DELETE CASCADE
                ) WITHOUT ROWID''')
            db.execute('''CREATE TABLE IF NOT EXISTS sidebar(
                project TEXT, run TEXT, sequence INTEGER, published REAL, PRIMARY KEY(project,run))''')
        with db:
            yield db
    finally:
        db.close()


def source_file(project, path):
    if not isinstance(path, str) or len(path)>240 or REDACT.search(path):
        return ''
    if not re.fullmatch(r'(?:[\w-]{1,48}/){0,12}[\w.-]{1,64}\.(?:swift|py|[cm]?[jt]sx?|rs|go|java|c|cpp|h|sh|css|html|kt|rb|md|sql|vue|m|mm)',path):
        return ''
    base = Path(project)
    target = base/path
    try:
        if target.name.startswith('.') or target.resolve()!=target or not target.is_relative_to(base):
            return ''
    except (OSError, RuntimeError):
        return ''  # An unavailable source or a symlink loop must not lose the activity.
    return path


def file_key(path):
    return unicodedata.normalize('NFC',path).casefold()


def _overlap(db, project, run, agent, file, now):
    others = [r for r in db.execute("""SELECT rowid,pid,birth,file,steps FROM activity
        WHERE project=? AND (run<>? OR id<>?) AND stage IN ('edit','write') AND state='running'""",
                                    (project,run,agent)) if isinstance(r['file'],str) and file_key(r['file'])==file_key(file)]
    live = births({r['pid'] for r in others})
    warning = dict(at=now,label='동시 편집 · '+file)
    conflict = False
    for other in others:
        if live.get(other['pid'])==other['birth']:
            conflict = True
            steps = [warning,*_steps(other['steps'],pending=True)[:23]]
            db.execute('UPDATE activity SET steps=? WHERE rowid=?',(json.dumps(steps,ensure_ascii=False),other['rowid']))
    return warning if conflict else None


def _prune(db, cutoff):
    # Keep the ancestry of long-running sessions, including any completed parent.
    stale = db.execute('''SELECT project,run,pid,birth FROM activity GROUP BY project,run
                          HAVING max(updated)<?''',(cutoff,)).fetchall()
    live = births({r['pid'] for r in stale})
    for r in stale:
        if live.get(r['pid'])!=r['birth']:
            for table in ('activity','sidebar'):
                db.execute(f'DELETE FROM {table} WHERE project=? AND run=?',(r['project'],r['run']))


def _label(value, pattern):
    return value if isinstance(value,str) and re.fullmatch(pattern,value) and not REDACT.search(value) else ''


def _delta(amount, name, previous):
    from relay_journal import _count, _number
    valid = _number if name=='cost' else _count
    if not valid(amount) or amount>=10**12:
        return previous
    # NULL means no report yet. A damaged total cannot be rebuilt from a delta.
    if previous is None:
        return amount
    return previous + amount if valid(previous) else previous


def _child_title(db, project, run, role, old, file):
    # Allocate once under the write lock. Clearing a finished sibling must not
    # rename a running worker or give its number to a concurrent sibling.
    if old:
        title = old['title']
    else:
        last = db.execute("""SELECT title FROM activity WHERE project=? AND run=? AND parent<>''
                             ORDER BY started DESC, rowid DESC LIMIT 1""",(project,run)).fetchone()
        match = last and re.match(r'^\S+ (\d+)\b',last[0])
        title = f'{ROLES[role]} {int(match[1])+1 if match else 1}'
    if file and ' · ' not in title:
        path = Path(file)
        title += ' · ' + (path.parent.name or path.stem)[:24]
    return title


def claude_usage(project, pid, run, agent, tokens_in, tokens_out, cost=None, *, model=''):
    """A live interactive status line can be the first observation of a session."""
    values = [_delta(value,key,None) for key,value in
              (('input',tokens_in),('output',tokens_out),('cost',cost))]
    if not model and all(value is None for value in values):
        return
    birth = births([pid]).get(pid)
    if not birth:
        return
    child = agent!=run
    event = dict(kind='claude',run=run,id=agent,parent=run if child else '',role='worker' if child else 'lead',
                 state='waiting',stage='start',model=model)
    append(project,pid,birth,event,snapshot=values)


def _sidebar_state(db, project, run, kind, now, ended, changed):
    # Claude hooks run in separate processes. Order reports under the same lock
    # as the rows, even on a clock tie. Never hold this lock over a Herdr RPC.
    last = db.execute('SELECT sequence,published FROM sidebar WHERE project=? AND run=?',(project,run)).fetchone()
    if not changed and last and last['published'] is not None and now-last['published']<120:
        return
    sequence = max(int(now*1_000_000),last['sequence']+1 if last else 1)
    db.execute('INSERT OR REPLACE INTO sidebar(project,run,sequence) VALUES(?,?,?)',(project,run,sequence))
    count,blocked,busy,asking = db.execute("""SELECT coalesce(sum(parent<>''),0),
        coalesce(sum(parent<>'' AND state='blocked'),0),max(state='running'),max(state='blocked')
        FROM activity WHERE project=? AND run=? AND state IN (?,?,?)""",(project,run,*ACTIVE)).fetchone()
    status = 'blocked' if asking else 'working' if busy or count else 'idle'
    return (project,run,sequence),(kind,count,blocked,sequence,ended,status)


def published(project,run,sequence):
    # Until the counter itself is delivered, the next event (even running →
    # running) republishes the current aggregate. A late ack cannot erase it.
    with database(True) as db:
        db.execute('UPDATE sidebar SET published=? WHERE project=? AND run=? AND sequence=?',
                   (time.time(),project,run,sequence))


def append(project, pid, birth, event, *, snapshot=None):
    from relay_journal import _count, _display_text
    run, agent = event['run'], event['id']
    parent, kind, role = event['parent'], event['kind'], event['role']
    stage, state = event['stage'], event['state']
    if not (re.fullmatch('[0-9a-f]{32}',run) and re.fullmatch('[0-9a-f]{32,64}',agent)
            and ((agent==run and parent=='' and role=='lead') or
                 (agent!=run and parent!=agent and re.fullmatch('[0-9a-f]{32,64}',parent) and role in ('worker','scout','review')))
            and kind in ('omp','claude') and stage in STAGES and state in ACTIVE+END):
        return
    project_id = key(project)
    args = project_id,run,agent
    with database(True) as db:
        db.text_factory = _display_text
        db.execute('BEGIN IMMEDIATE')
        now = time.time()
        old = db.execute('''SELECT activity.*, sequence FROM activity
            LEFT JOIN activity_clock USING(project,run,id) WHERE project=? AND run=? AND id=?''',args).fetchone()
        if old and (old['pid']!=pid or old['birth']!=birth or old['kind']!=kind or old['parent']!=parent):
            return
        if snapshot is not None:
            # StatusLine and SessionStart race on startup. Whichever arrives
            # first opens the lead. Later snapshots never change its lifecycle.
            # A foreground child report normally arrives after SubagentStop.
            if old:
                model = event.get('model') or old['model']
                if model!=old['model'] or any(v is not None and old[k]!=v for k,v in zip(('input','output','cost'),snapshot)):
                    db.execute("""UPDATE activity SET input=coalesce(?,input),output=coalesce(?,output),
                                  cost=coalesce(?,cost),model=? WHERE project=? AND run=? AND id=?""",
                               (*snapshot,model,*args))
                return
            if parent:
                return  # Never recreate a cleared or unobserved child.
        last = 0
        if old:
            last = max((old[k] for k in ('seq','sequence') if _count(old[k])),default=0)
            if not last and 'seq' in event and state not in END:
                # No trustworthy cursor on an older, already damaged row.
                return
        seq = event.get('seq',last+1)
        if not _count(seq) or seq<=last:
            return
        # A failed/interrupted Claude turn may be followed by a fresh prompt in the same session.
        restarting = (kind=='claude' and not parent and state=='running' and old
                      and old['state'] in ('failed','interrupted'))
        if old and old['state'] in END and not restarting:
            return
        if old and kind=='claude' and stage=='start' and old['stage']!='start' and (parent or state=='waiting'):
            return  # Delayed startup hooks cannot undo a tool or an approval request.
        if not old and parent:
            owner = db.execute('SELECT pid,birth,state FROM activity WHERE project=? AND run=? AND id=?',
                               (project_id,run,parent)).fetchone()
            if not owner or owner['pid']!=pid or owner['birth']!=birth or owner['state'] in END:
                return
        if not old and not parent:
            _prune(db,now-7*86400)
        model = _label(event.get('model'),r'[\w.-]+(?:[/:][\w.+-]+){0,5}') or (old['model'] if old else '')
        title = _label(event.get('title'),r'[\w가-힣][\w가-힣 ·-]{0,47}') or (old['title'] if old else '')
        file = source_file(project,event.get('file')) if stage in ('edit','write','read') else ''
        steps = _steps(old['steps'],pending=True) if old else []
        if old:
            role = old['role']
        step = dict(at=now)
        if kind=='claude':
            if parent:
                title = _child_title(db,project_id,run,role,old,file)
            # Each hook runs in a separate process. Carry only an unresolved
            # delegation outcome on the latest step until a retry or new turn.
            failure = next((s.pop('failure') for s in steps if 'failure' in s),None)
            if event.get('newTurn') or event.get('delegated'):
                failure = None
            if stage in FAILURES:
                failure = stage
            if failure and state in ('waiting','done') and stage in ('finish','stop'):
                stage = failure
                if state=='done':
                    state = 'failed'
            if failure and state in ACTIVE:
                step['failure'] = failure
        step['label'] = STAGES[stage] + (' · '+file if file else '')
        repeat_start = old and kind=='claude' and stage==old['stage']=='start' and state==old['state']
        resumed_read = old and kind=='omp' and stage=='read' and event.get('resumed') is True
        if not repeat_start and not resumed_read:
            steps.insert(0,step)
        if stage in ('edit','write') and file and (not old or old['file']!=file or old['stage']!=stage):
            warning = _overlap(db,*args,file,now)
            if warning:
                steps.insert(0,warning)
        totals = snapshot or [_delta(event.get(k),k,old[k] if old else None) for k in ('input','output','cost')]
        db.execute('INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
                   (*args,parent,pid,birth,kind,role,model,title,state,stage,file,old['started'] if old else now,
                    now,seq,*totals,json.dumps(steps[:24],ensure_ascii=False)))
        if kind=='omp':
            db.execute('INSERT INTO activity_clock VALUES(?,?,?,?)',(*args,seq))
        if not parent and state in END:
            db.execute("""UPDATE activity SET state='interrupted',stage='stop',updated=?
                          WHERE project=? AND run=? AND state IN (?,?,?)""", (now,project_id,run,*ACTIVE))
        if os.environ.get('HERDR_ENV')=='1' and snapshot is None:
            return _sidebar_state(db,project_id,run,kind,now,not parent and state in END,
                                  not old or state!=old['state'])


def _steps(raw, *, pending=False):
    from relay_journal import _number
    if not isinstance(raw,str):
        return []
    try:
        steps = json.loads(raw)
    except (ValueError, RecursionError):
        return []
    if not isinstance(steps,list):
        return []
    result = []
    for s in steps:
        if (not isinstance(s,dict) or not _number(s.get('at')) or not isinstance(s.get('label'),str)
                or re.search(r'[\ud800-\udfff]',s['label'])):
            continue
        step = dict(at=s['at'],label=s['label'])
        # Only the writer carries Claude's pending failure to the next event.
        if pending and s.get('failure') in FAILURES:
            step['failure'] = s['failure']
        result.append(step)
        if len(result)==24:
            break
    return result


def rows(project,clear=False):
    from relay_journal import _count, _display_text, _number, _valid_row
    project_id = key(project)
    with database(clear) as db:
        if db is None:
            return []
        if clear:
            db.execute('BEGIN IMMEDIATE')
        db.text_factory = _display_text
        data = [r for r in db.execute('SELECT * FROM activity WHERE project=? ORDER BY started',(project_id,))
                if (r['stage'] in STAGES and r['state'] in ACTIVE+END and r['run'] and r['id'] and
                    _valid_row(r, ('run','id','parent','birth','kind','role','model','title','file'),
                               ('started','updated'), ('pid',)))]
        live = births({r['pid'] for r in data if r['state'] in ACTIVE})
        cutoff = time.time()-7*86400
        keep = set()
        for row in reversed(data):
            run = row['run']
            if ((row['state'] in ACTIVE and live.get(row['pid'])==row['birth']) or (run,row['id']) in keep
                    or (not clear and row['updated']>=cutoff)):
                keep.update(((run,row['id']),(run,row['parent']),(run,run)))
        result = []
        remove = []
        for record in data:
            row = dict(record)
            active = row['state'] in ACTIVE
            if active and live.get(row['pid'])!=row['birth']:
                row.update(state='interrupted',stage='stop')
                active = False
            if (row['run'],row['id']) not in keep:
                remove.append((project_id,row['run'],row['id']))
                continue
            stage = row['stage']
            for field in ('birth','project','seq'):
                del row[field]
            row.update(active=active,editing=active and stage in ('edit','write'),focusable=False,
                       stage=STAGES[stage],steps=_steps(row['steps']))
            for field in ('input','output'):
                if not _count(row[field]):
                    row[field] = None
            if not _number(row['cost']):
                row['cost'] = None
            if row['kind']=='claude' and any(row[k] is not None for k in ('input','output','cost')):
                row['usageScope'] = 'request' if row['parent'] else 'context'
            result.append(row)
        if clear:
            db.executemany('DELETE FROM activity WHERE project=? AND run=? AND id=?',remove)
            db.executemany('DELETE FROM sidebar WHERE project=? AND run=?',
                           ((p,run) for p,run,agent in remove if agent==run))
        return result
