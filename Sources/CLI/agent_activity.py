"""Private, bounded observations, never launch receipts or dialogue."""
from contextlib import contextmanager
import json
import math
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
          'review':'검토', 'test':'검증', 'wait':'입력 대기', 'finish':'응답 종료', 'error':'오류', 'stop':'종료'}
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
            db.execute(SCHEMA)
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
    if target.name.startswith('.') or target.resolve()!=target or not target.is_relative_to(base):
        return ''
    return path


def file_key(path):
    return unicodedata.normalize('NFC',path).casefold()


def _overlap(db, project, run, agent, file, now):
    others = [r for r in db.execute("""SELECT rowid,pid,birth,file,steps FROM activity
        WHERE project=? AND (run<>? OR id<>?) AND stage IN ('edit','write') AND state='running'""",
                                    (project,run,agent)) if file_key(r['file'])==file_key(file)]
    live = births({r['pid'] for r in others})
    warning = dict(at=now,label='동시 편집 · '+file)
    conflict = False
    for other in others:
        if live.get(other['pid'])==other['birth']:
            conflict = True
            steps = [warning,*json.loads(other['steps'])[:23]]
            db.execute('UPDATE activity SET steps=? WHERE rowid=?',(json.dumps(steps,ensure_ascii=False),other['rowid']))
    return warning if conflict else None


def _prune(db, cutoff):
    # Keep the ancestry of long-running sessions, including any completed parent.
    stale = db.execute('''SELECT project,run,pid,birth FROM activity GROUP BY project,run
                          HAVING max(updated)<?''',(cutoff,)).fetchall()
    live = births({r['pid'] for r in stale})
    db.executemany('DELETE FROM activity WHERE project=? AND run=?',
                   ((r['project'],r['run']) for r in stale if live.get(r['pid'])!=r['birth']))


def _label(value, pattern):
    return value if isinstance(value,str) and re.fullmatch(pattern,value) and not REDACT.search(value) else ''


def _delta(event, name, previous):
    amount = event.get(name)
    if (type(amount) is int or name=='cost' and type(amount) is float) and 0 <= amount < 10**12 and math.isfinite(amount):
        return (previous or 0) + amount
    return previous


def append(project, pid, birth, event):
    run, agent = event['run'], event['id']
    parent, kind, role = event['parent'], event['kind'], event['role']
    stage, state = event['stage'], event['state']
    if not (re.fullmatch('[0-9a-f]{32}',run) and re.fullmatch('[0-9a-f]{32,64}',agent)
            and ((agent==run and parent=='' and role=='lead') or
                 (agent!=run and parent!=agent and re.fullmatch('[0-9a-f]{32,64}',parent) and role in ('worker','scout','review')))
            and kind in ('omp','claude') and stage in STAGES and state in ACTIVE+END):
        return
    now = time.time()
    project_id = key(project)
    args = project_id,run,agent
    with database(True) as db:
        db.execute('BEGIN IMMEDIATE')
        old = db.execute('SELECT * FROM activity WHERE project=? AND run=? AND id=?',args).fetchone()
        seq = event.get('seq',old['seq']+1 if old else 1)
        if type(seq) is not int or not 0 < seq < 2**53:
            return
        # A failed/interrupted Claude turn may be followed by a fresh prompt in the same session.
        restarting = (kind=='claude' and not parent and state=='running' and old
                      and old['state'] in ('failed','interrupted'))
        if old and (old['seq']>=seq or (old['state'] in END and not restarting)
                    or old['pid']!=pid or old['birth']!=birth or old['kind']!=kind or old['parent']!=parent):
            return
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
        steps = json.loads(old['steps']) if old else []
        label = STAGES[stage] + (' · '+file if file else '')
        steps.insert(0,dict(at=now,label=label))
        if stage in ('edit','write') and file and (not old or old['file']!=file or old['stage']!=stage):
            warning = _overlap(db,*args,file,now)
            if warning:
                steps.insert(0,warning)
        totals = [_delta(event,k,old[k] if old else None) for k in ('input','output','cost')]
        if old:
            role = old['role']
        db.execute('INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
                   (*args,parent,pid,birth,kind,role,model,title,state,stage,file,old['started'] if old else now,
                    now,seq,*totals,json.dumps(steps[:24],ensure_ascii=False)))
        if not parent and state in END:
            db.execute("""UPDATE activity SET state='interrupted',stage='stop',updated=?
                          WHERE project=? AND run=? AND state IN (?,?,?)""", (now,project_id,run,*ACTIVE))
        if os.environ.get('HERDR_ENV')=='1' and (not old or state!=old['state'] or int(now/120)!=int(old['updated']/120)):
            counts = db.execute('''SELECT count(*),sum(state='blocked') FROM activity
                                  WHERE project=? AND run=? AND parent<>'' AND state IN (?,?,?)''',
                                (project_id,run,*ACTIVE)).fetchone()
            return kind,counts[0],counts[1] or 0,int(now*1_000_000),not parent and state in END


def rows(project,clear=False):
    project_id = key(project)
    with database(clear) as db:
        if db is None:
            return []
        if clear:
            db.execute('BEGIN IMMEDIATE')
        data = db.execute('SELECT * FROM activity WHERE project=? ORDER BY started',(project_id,)).fetchall()
        live = births({r['pid'] for r in data if r['state'] in ACTIVE})
        cutoff = time.time()-7*86400
        keep = set()
        for row in reversed(data):
            if ((row['state'] in ACTIVE and live.get(row['pid'])==row['birth']) or row['id'] in keep
                    or (not clear and row['updated']>=cutoff)):
                keep.update((row['id'],row['parent']))
        result = []
        remove = []
        for record in data:
            row = dict(record)
            active = row['state'] in ACTIVE
            if active and live.get(row['pid'])!=row['birth']:
                row.update(state='interrupted',stage='stop')
                active = False
            if row['id'] not in keep:
                remove.append((project_id,row['run'],row['id']))
                continue
            stage = row['stage']
            for field in ('birth','project','seq'):
                del row[field]
            row.update(active=active,editing=active and stage in ('edit','write'),focusable=False,
                       stage=STAGES[stage],steps=json.loads(row['steps']))
            result.append(row)
        if clear:
            db.executemany('DELETE FROM activity WHERE project=? AND run=? AND id=?',remove)
        return result
