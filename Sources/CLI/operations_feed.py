"""Private status, incident and publisher database. All changes use named actions."""
from datetime import datetime
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
import sys
import time

sys.path.insert(0,str(Path(__file__).resolve().parent))
import incident_recovery as recovery
import public_notices as notices
import service_snapshot

ROOT=Path.home()/'Library/Application Support/MARU WorkBench/observations'
IDENT=re.compile(r'[A-Za-z0-9_.-]{1,64}')


def database():
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    target=ROOT/'history.sqlite'
    if ROOT.is_symlink() or target.is_symlink() or ROOT.stat().st_uid!=os.getuid():
        raise ValueError('저장소 권한을 확인하세요.')
    ROOT.chmod(0o700)
    db=sqlite3.connect(target,timeout=5)
    db.executescript('''CREATE TABLE IF NOT EXISTS events(
        id TEXT PRIMARY KEY,title TEXT,started INTEGER,updated INTEGER,total INTEGER,urgent INTEGER,ack INTEGER,sent INTEGER);
        CREATE TABLE IF NOT EXISTS logs(id TEXT PRIMARY KEY,path TEXT,kind TEXT,identity TEXT,pos INTEGER,
            stamp INTEGER,seen INTEGER,received INTEGER,errors INTEGER,interval INTEGER);
        CREATE TABLE IF NOT EXISTS hosts(id TEXT PRIMARY KEY, observed TEXT, data TEXT);
        CREATE TABLE IF NOT EXISTS delivery(
            event TEXT,route TEXT,attempts INTEGER,due INTEGER,accepted INTEGER,PRIMARY KEY(event,route));
        CREATE TRIGGER IF NOT EXISTS forget_delivery AFTER DELETE ON events
            BEGIN DELETE FROM delivery WHERE event=old.id; END;
        CREATE TRIGGER IF NOT EXISTS reset_delivery AFTER UPDATE ON events
            WHEN new.ack=1 OR new.urgent>old.urgent OR new.sent=1
            BEGIN DELETE FROM delivery WHERE event=new.id; END;
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT);''')
    notices.schema(db)
    recovery.schema(db)
    return db


def setting(db,key,default=''):
    return (db.execute('SELECT value FROM settings WHERE key=?',(key,)).fetchone() or (default,))[0]


def put(db,key,value):
    db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)',(key,value))


def emit(db,source,key,title,urgent=True):
    if (not isinstance(source,str) or not IDENT.fullmatch(source) or
            not isinstance(key,str) or not IDENT.fullmatch(key) or
            not isinstance(title,str) or not title.strip() or len(title)>160):
        raise ValueError('사건 식별자 또는 제목을 확인하세요.')
    if type(urgent) is not bool:
        raise ValueError('긴급 여부는 true 또는 false로 지정하세요.')
    if source=='ntfy' and db.execute('SELECT 1 FROM events WHERE id=?',('ntfy.'+key,)).fetchone():
        return False
    now=int(time.time())
    # The count is also the approval version. Never saturate or promote it to REAL.
    changed=db.execute('''INSERT INTO events VALUES(?,?,?,?,1,?,0,0)
        ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,total=events.total+1,title=excluded.title,
        sent=CASE WHEN events.ack=1 OR excluded.urgent>events.urgent THEN 0 ELSE events.sent END,
        urgent=excluded.urgent,ack=0
        WHERE typeof(events.total)='integer' AND events.total BETWEEN 1 AND ?''',
        (source+'.'+key,title,now,now,urgent,2**63-2)).rowcount
    if not changed:
        raise ValueError('사건 누적 횟수를 더 늘릴 수 없습니다. 기존 기록을 확인하세요.')
    db.execute('DELETE FROM events WHERE updated<?',(now-30*86400,))
    return True


def record(source,key,title,urgent=True):
    with database() as db:
        emit(db,source,key,title,urgent)


def events(db,unsent=False,route=None):
    sql='SELECT id,title,updated,total,urgent,ack'
    args=()
    if route:
        sql+=", (SELECT ticket FROM recovery_targets WHERE event=events.id AND route=? AND state='pending')"
        args=(route,)
    sql+=' FROM events '
    if unsent:
        sql+='WHERE sent=0 AND ack=0 '
    if route:
        if route=='ntfy':
            sql+="AND id NOT LIKE 'ntfy.%' "
        sql+='''AND NOT EXISTS (SELECT 1 FROM delivery WHERE event=id AND route=?
                 AND (accepted=1 OR attempts>=3 OR due>?)) '''
        args+=(route,int(time.time()))
    items=[]
    for row in db.execute(sql+'ORDER BY ack,urgent DESC,updated DESC LIMIT 100',args):
        i,t,u,n,urgent,ack=row[:6]
        item=dict(id=i,title=t,detail=f'{time.strftime("%m-%d %H:%M",time.localtime(u))} · 누적 {n}회',
                  status='확인함' if ack else '긴급' if urgent else '일반',warning=bool(urgent and not ack),count=n)
        if route and row[6]:
            item['recoveryTicket']=row[6]
        items.append(item)
    return items


def claim_deliveries(db,routes):
    # Reserve before handing a batch to another process. A crashed sender cannot
    # cause an immediate replay; an accepted channel never waits for the other.
    if not db.in_transaction:
        db.execute('BEGIN IMMEDIATE')
    now=int(time.time())
    batches={}
    for route in routes:
        if route not in ('local','ntfy'):
            raise ValueError('알림 경로를 확인하세요.')
        rows=events(db,True,route)
        if not rows:
            continue
        db.executemany('''INSERT INTO delivery VALUES(?,?,1,?,0)
            ON CONFLICT(event,route) DO UPDATE SET attempts=attempts+1,due=?''',
            ((row['id'],route,now+60,now+300) for row in rows))
        put(db,'delivery.attempt.'+route,str(now))
        batches[route]=rows
    return batches


def valid_event_count(key,count):
    return (isinstance(key,str) and bool(key) and type(count) is int and 1<=count<2**63)


def accept_delivery(db,request):
    route=request.get('route')
    routes=request.get('routes')
    if (not isinstance(routes,list) or route not in routes or
            any(item not in ('local','ntfy') for item in routes)):
        raise ValueError('알림 경로를 확인하세요.')
    counts=request.get('counts')
    if not isinstance(counts,dict) or not counts or any(
            not valid_event_count(key,count) for key,count in counts.items()):
        raise ValueError('알림 사건별 누적 횟수를 확인하세요.')
    tickets=request.get('recoveryTickets',{})
    if not isinstance(tickets,dict) or any(key not in counts or not isinstance(ticket,str) or not ticket
                                           for key,ticket in tickets.items()):
        raise ValueError('복구 영수증을 확인하세요.')
    for key,count in counts.items():
        changed=db.execute('''UPDATE delivery SET accepted=1 WHERE event=? AND route=? AND accepted=0
            AND EXISTS (SELECT 1 FROM events WHERE id=? AND total=? AND ack=0)
            AND coalesce((SELECT ticket FROM recovery_targets
                WHERE event=delivery.event AND route=delivery.route AND state='pending'),'')=?''',
            (key,route,key,count,tickets.get(key,''))).rowcount
        if not changed:
            continue
        put(db,'delivery.accepted.'+route,str(int(time.time())))
        db.execute("UPDATE recovery_targets SET state='accepted' WHERE event=? AND route=? AND state='pending'",(key,route))
        # A released path may not yet have been claimed. Keep it eligible and avoid resending
        # accepted paths until every outstanding delivery, including those retries, is accounted for.
        db.execute('''UPDATE events SET sent=1 WHERE id=? AND total=?
            AND NOT EXISTS (SELECT 1 FROM delivery WHERE event=events.id AND accepted=0)
            AND NOT EXISTS (SELECT 1 FROM recovery_targets WHERE event=events.id AND state='pending')''',(key,count))


def log_check(db,key):
    try:
        stamp=int(setting(db,key,'0'))
        if stamp<0:
            return 0,'오류'
        return stamp,time.strftime('%m-%d %H:%M:%S',time.localtime(stamp)) if stamp else '없음'
    except (TypeError,ValueError,OverflowError,OSError):
        return 0,'오류'


def monitoring_status(db):
    last,check=log_check(db,'logCheck')
    if not last:
        return '수집기 확인 기록 '+check
    elapsed=time.time()-last
    state='수집 지연 · 예약과 권한 확인 필요' if elapsed>120 or elapsed<0 else '최근 확인'
    return f'{state} · {check} · {setting(db,"logWorker")}'


def observation_time(value):
    if not isinstance(value,str):
        return None
    try:
        stamp=datetime.fromisoformat(value[:-1]+'+00:00' if value.endswith('Z') else value)
    except ValueError:
        return None
    return stamp if stamp.tzinfo else None


def valid_snapshot(data):
    if (not isinstance(data,dict) or not observation_time(data.get('observed'))
            or not isinstance(data.get('coverage'),str)):
        return False
    for group in (data.get('rows'),data.get('assets',[])):
        if not isinstance(group,list) or any(
                not isinstance(row,dict) or type(row.get('warning')) is not bool or
                not all(isinstance(row.get(key),str) for key in ('id','title','status','detail'))
                for row in group):
            return False
    return True


def stored_snapshot(db,role):
    row=db.execute('SELECT observed,data FROM hosts WHERE id=?',(role,)).fetchone()
    if not row:
        return None,None
    observed,raw=row
    try:
        data=json.loads(raw)
    except (TypeError,ValueError,RecursionError):
        data=None
    if not valid_snapshot(data) or data['observed']!=observed:
        return observed,None
    return observed,data


def read_snapshot(db,role):
    if role=='local':
        data=service_snapshot.snapshot()
    elif role in ('home','brain'):
        import token_servers
        payload=Path(service_snapshot.__file__).read_bytes()
        result=subprocess.run(token_servers.connection(role),input=payload,timeout=60,capture_output=True)
        if result.returncode or len(result.stdout)>5_000_000:
            raise ValueError('원격 상태 확인 실패 · 연결과 승인된 계정을 확인하세요.')
        data=json.loads(result.stdout)
    else:
        raise ValueError('등록 기기를 선택하세요.')
    if not valid_snapshot(data):
        raise ValueError('기기 상태 관측 형식을 확인하세요.')
    if not db.in_transaction:
        db.execute('BEGIN IMMEDIATE')
    observed,old=stored_snapshot(db,role)
    # A damaged payload cannot supply previous warnings, but its timestamp
    # still guards against replacing the observation with an older probe.
    last=observation_time(observed)
    if last and last>=observation_time(data['observed']):
        raise ValueError('이전 시각의 관측입니다. 기기 시간을 확인하세요.')
    previous={r['id']:r for r in old['rows']} if old else {}
    for row in data['rows']:
        if row['warning'] and not previous.get(row['id'],{}).get('warning'):
            emit(db,role,hashlib.sha256(row['id'].encode()).hexdigest()[:24],'서비스 직전 실행 오류 · 상태 재확인 필요',False)
    db.execute('INSERT OR REPLACE INTO hosts VALUES(?,?,?)',(role,data['observed'],json.dumps(data)))
    return data


LOG_CHUNK=1024*1024
LOG_CHUNKS=4
LOG_FINGERPRINT=64
AUDIT_SIGNAL=re.compile('audit (?:disabled|stopped)|privilege granted|administrator added|감사 중단',re.I)


def log_cursor(db,key,status=''):
    # Older cursors recorded format faults only in the visible collector status.
    cur=dict(discard=False,dropped=0,fp='',backlog=0,malformed=status=='형식 오류')
    try:
        saved=json.loads(setting(db,'cursor.'+key,'') or '{}')
        if isinstance(saved,dict):
            for name,value in cur.items():
                if isinstance(saved.get(name),type(value)):
                    cur[name]=saved[name]
    except ValueError:
        pass
    return cur


def cursor_fingerprint(fd,key,pos):
    # Hash only (never store) the min(pos,LOG_FINGERPRINT) bytes that end exactly at the cursor.
    length=min(pos,LOG_FINGERPRINT)
    if length<=0:
        return ''
    data=os.pread(fd,length,pos-length)
    if len(data)!=length:
        return ''
    return hashlib.sha256(key.encode()+b'\0'+data).hexdigest()


def audit_signal(record):
    if isinstance(record,str):
        return bool(AUDIT_SIGNAL.search(record))
    # Match decoded values, not JSON escapes or field names. Avoid recursion
    # on nested records that were just within the JSON decoder's depth limit.
    pending=[record]
    while pending:
        item=pending.pop()
        if isinstance(item,str):
            if AUDIT_SIGNAL.search(item):
                return True
        elif isinstance(item,dict):
            pending.extend(item.values())
        elif isinstance(item,list):
            pending.extend(item)
    return False


def scan_log(kind,data):
    good=bad=0
    signal=False
    for line in data.splitlines():
        if not line.strip():
            continue
        # Retain counters and fixed event types, never log text or account identifiers.
        try:
            record=line.decode('utf-8')
            if kind=='syslog':
                valid=re.match(r'^(?:<\d{1,3}>|[A-Z][a-z]{2}\s+\d+\s+\d\d:|\d{4}-\d\d-\d\d[T ])',record)
            elif kind=='activity':
                valid=re.search(r'(?:CPU|%idle|%user|\d\d:\d\d:\d\d|Average:)',record)
            else:
                record=json.loads(record)
                valid=isinstance(record,dict) and any(k in record for k in ('event','eventID','eventMessage','message'))
        except (ValueError,RecursionError):
            # Invalid UTF-8, broken JSON or deep nesting faults only this record.
            valid=False
        if not valid:
            bad+=1
            continue
        good+=1
        if not signal and kind!='activity' and audit_signal(record):
            signal=True
    return good,bad,signal


def inspect_log(db,entry):
    key,path,kind,identity,pos,stamp,seen,received,errors,interval=entry
    now=int(time.time())
    prior=setting(db,'status.'+key)
    status='수집 중'
    recent=0
    oversize=False
    notes=[]  # emitted only after the read fully succeeded, so a failed run leaves no trace
    original=(identity,pos,seen,received,errors)
    try:
        with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as stream:
            info=os.fstat(stream.fileno())
            current=f'{info.st_dev}:{info.st_ino}'
            if not stat.S_ISREG(info.st_mode) or (identity and identity!=current):
                put(db,'status.'+key,'파일 교체 · 재등록 필요')
                if setting(db,'changed.'+key)!=current:
                    emit(db,'rotation',key,'로그 원본 변경 · 재등록 필요')
                    put(db,'changed.'+key,current)
                return
            fd=stream.fileno()
            cur=log_cursor(db,key,prior)
            # Same inode, but the bytes just before our cursor are no longer the ones
            # we consumed: copytruncate followed by growth past the old size.
            rewritten=bool(identity and pos>0 and cur['fp'] and
                           (info.st_size<pos or cursor_fingerprint(fd,key,pos)!=cur['fp']))
            if not identity or info.st_size<pos or rewritten:
                if identity:
                    notes.append(('rotation',key,'로그 순환 · 이전 파일의 마지막 구간 확인 필요',False))
                pos=0
                cur['discard']=False
            fresh=0
            for _ in range(LOG_CHUNKS):
                chunk=os.pread(fd,LOG_CHUNK,pos)
                if not chunk:
                    break
                if cur['discard']:
                    # Remainder of an oversized record: never parsed, skipped up to its newline.
                    cut=chunk.find(b'\n')
                    if cut<0:
                        pos+=len(chunk)
                    else:
                        pos+=cut+1
                        cur['discard']=False
                    continue
                end=chunk.rfind(b'\n')+1
                if not end:
                    if len(chunk)<LOG_CHUNK:
                        break
                    cur['discard']=True
                    cur['dropped']+=1
                    oversize=True
                    pos+=len(chunk)
                    continue
                good,bad,signal=scan_log(kind,chunk[:end])
                if good:
                    seen=now
                    received+=good
                    fresh+=good
                errors+=bad
                recent+=bad
                if signal:
                    notes.append(('audit',key,'감사 또는 관리자 권한 변경 신호 · 확인 필요'))
                pos+=end
            # EOF, blank lines and partial records say nothing about the source format.
            if recent or fresh:
                cur['malformed']=bool(recent)
            if oversize or cur['discard']:
                status='레코드 크기 제한 초과'
            elif cur['malformed']:
                status='형식 오류'
            elif not fresh and now-(seen or stamp)>2*interval:
                status='무활동 · 원천 확인 필요'
            if not seen and not fresh and status=='수집 중':
                status='레코드 대기'
            identity=current
            cur['fp']=cursor_fingerprint(fd,key,pos)
            cur['backlog']=max(0,os.fstat(fd).st_size-pos)
            put(db,'cursor.'+key,json.dumps(cur))
            put(db,'checked.'+key,str(now))
    except OSError:
        # Cursor, counters and discard flag all stay at their last consistent values.
        status='접근 제한·연결 끊김'
        identity,pos,seen,received,errors=original
        notes=[]
    for note in notes:
        emit(db,*note)
    db.execute('UPDATE logs SET identity=?,pos=?,seen=?,received=?,errors=? WHERE id=?',
               (identity,pos,seen,received,errors,key))
    if prior!=status:
        if status not in ('수집 중','레코드 대기'):
            emit(db,'collector',key,'로그 수집 · '+status,status!='무활동 · 원천 확인 필요')
        elif prior and prior not in ('수집 중','레코드 대기'):
            emit(db,'collector',key,'로그 수집 재개',False)
        put(db,'status.'+key,status)


def clear_log_state(db,key):
    db.execute('DELETE FROM settings WHERE key IN (?,?,?,?)',
               ('status.'+key,'changed.'+key,'cursor.'+key,'checked.'+key))


def register_log(db,r):
    path=Path(r['path'])
    kind=r['kind']
    if (not path.is_absolute() or path.is_symlink() or not path.is_file() or
            kind not in ('syslog','audit','activity','unified')):
        raise ValueError('승인된 로그 파일과 형식을 선택하세요.')
    path=str(path.parent.resolve(strict=True)/path.name)
    key=hashlib.sha256(path.encode()).hexdigest()[:20]
    info=os.stat(path,follow_symlinks=False)
    if not stat.S_ISREG(info.st_mode):
        raise ValueError('일반 파일만 선택하세요.')
    interval=max(60,min(int(r['interval']),86400))
    # Only an explicit registration can approve a different file at this path.
    changed=db.execute('''INSERT INTO logs VALUES(?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,identity=excluded.identity,pos=0,
            stamp=excluded.stamp,seen=0,received=0,errors=0,interval=excluded.interval
        WHERE logs.identity!=excluded.identity''',
        (key,path,kind,f'{info.st_dev}:{info.st_ino}',0,int(time.time()),0,0,0,interval))
    if changed.rowcount:
        clear_log_state(db,key)
    else:
        # The same file keeps its byte cursor, discard state and cumulative counts.
        db.execute('UPDATE logs SET kind=?,interval=? WHERE id=? AND (kind!=? OR interval!=?)',
                   (kind,interval,key,kind,interval))


def logs(db):
    rows=[]
    for key,path,kind,identity,pos,stamp,seen,n,e,interval in db.execute('SELECT * FROM logs'):
        state=setting(db,'status.'+key,'대기')
        last=time.strftime('%m-%d %H:%M',time.localtime(seen)) if seen else '없음'
        cur=log_cursor(db,key)
        _,check=log_check(db,'checked.'+key)
        rows.append(dict(id=key,title=kind+' · '+Path(path).name,status=state,
                         detail=(f'확인 {n} · 형식 오류 {e} · 폐기 {cur["dropped"]} · 마지막 수신 {last} · 수집기 확인 {check}'
                                 f' · 커서 {pos} B · 적체 {cur["backlog"]} B · 예상 주기 {interval}초'),
                         cursor=pos,backlog=cur['backlog'],discarded=cur['dropped'],warning=state!='수집 중'))
    return rows


def address(text):
    addr=ipaddress.ip_address(text.strip())
    return getattr(addr,'ipv4_mapped',None) or addr


MAPPED=ipaddress.IPv6Network('::ffff:0:0/96')


def policy_network(text):
    try:
        net=ipaddress.ip_network(text.strip())
    except ValueError:
        raise ValueError('허용·차단 주소와 대역을 확인하세요.') from None
    if net.version==6 and net.overlaps(MAPPED):
        # A wider prefix also covers native IPv6. Never silently discard one
        # family or expand an exception to all IPv4 addresses.
        if net.prefixlen<MAPPED.prefixlen:
            raise ValueError('매핑된 IPv4와 일반 IPv6를 함께 포함하는 대역은 나눠서 지정하세요.')
        return ipaddress.IPv4Network((net.network_address.ipv4_mapped,net.prefixlen-MAPPED.prefixlen))
    return net


def decide(r):
    if (not all(isinstance(r.get(key),str) for key in ('address','deny','permit','countries','blocked'))
            or not isinstance(r.get('country',''),str) or type(r.get('defaultDeny',True)) is not bool
            or type(r.get('until',0)) is not int):
        raise ValueError('주소와 접근 정책 입력 형식을 확인하세요.')
    try:
        target=address(r['address'])
    except ValueError:
        raise ValueError('테스트 주소를 확인하세요.') from None
    deny=[policy_network(x) for x in r['deny'].split(',') if x.strip()]
    permit=[policy_network(x) for x in r['permit'].split(',') if x.strip()]
    if any(a.overlaps(b) for a in deny for b in permit):
        raise ValueError('허용 예외와 차단 대역이 겹칩니다.')
    allowed={x.upper() for x in r['countries'].replace(',',' ').split()}
    blocked={x.upper() for x in r['blocked'].replace(',',' ').split()}
    country=r.get('country','').strip().upper()
    if allowed & blocked or any(not re.fullmatch('[A-Z]{2}',code) for code in (allowed|blocked|({country} if country else set()))):
        raise ValueError('국가 코드는 중복되지 않는 영문 두 자리로 지정하세요.')
    if any(target in net for net in deny):
        return '차단 · 명시한 IP 대역'
    if target.is_multicast:
        return '별도 검토 · 멀티캐스트 주소는 관리 연결로 사용할 수 없음'
    if not target.is_global or (target.version==6 and target.is_site_local):
        return '별도 검토 · 사설·예약 주소는 국가 추정 제외'
    if any(target in net for net in permit) and r.get('until',0)>time.time():
        return '허용 · 기한 내 IP 예외'
    if country in blocked:
        return '차단 · 국가 차단 목록'
    if country in allowed:
        return '허용 · 국가 허용 목록'
    return '차단 · 허용 목록에 없음' if allowed or r.get('defaultDeny',True) else '허용 · 기본 정책'


def evidence(db, key):
    row=db.execute('SELECT title,url,stamp,refs,revision,source FROM notices WHERE id=?',(key,)).fetchone()
    if not row:
        raise ValueError('현재 공지 판본을 다시 확인하세요.')
    title,url,stamp,refs,rev,source=row
    folder=ROOT/'SecurityBulletins'
    folder.mkdir(mode=0o700,exist_ok=True)
    if folder.is_symlink() or folder.stat().st_uid!=os.getuid():
        raise ValueError('지식 자료 폴더 권한을 확인하세요.')
    path=folder/(key+'.md')
    body=f'# {title}\n\n공개 공지 · 원문 대조 필요 · 자동 판정 아님\n\n{source} · {stamp}\n{url}\n\n{refs}\n\n판본 {rev}\n'.encode()
    digest=hashlib.sha256(body).hexdigest()
    previous=setting(db,'evidence.'+key)
    if path.is_symlink():
        raise ValueError('연결된 파일은 변경할 수 없습니다.')
    if path.exists():
        if path.stat().st_size>65536:
            raise ValueError('편집한 자료를 먼저 보관하세요.')
        actual=hashlib.sha256(path.read_bytes()).hexdigest()
        if actual==digest:
            put(db,'evidence.'+key,digest)
            return
        if previous!=actual:
            raise ValueError('편집한 자료를 먼저 보관하세요.')
    elif previous:
        raise ValueError('원본 자료 연결 해제 · 다시 등록하세요.')
    import tempfile
    with tempfile.NamedTemporaryFile(dir=folder,delete=False) as tmp:
        tmp.write(body)
    try:
        if previous:
            os.replace(tmp.name,path)
            emit(db,'notice',key,'인용한 공개 공지가 정정되었습니다. 근거를 다시 검토하세요.')
        else:
            os.link(tmp.name,path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)
    put(db,'evidence.'+key,digest)


def alert_patches(db):
    # Only local impact explicitly recorded against the current revision can
    # turn a public KEV match into an urgent incident. Never send asset details.
    active=set()
    for key,revision,product,version in db.execute('''
        SELECT n.id,n.revision,p.product,p.version FROM reviews r
        JOIN notices n ON n.id=r.id AND n.revision=r.revision
        JOIN patches p ON p.id=n.id
        WHERE r.verdict='영향 확인' AND p.response!='검증 완료'
        AND EXISTS(SELECT 1 FROM notice_refs a JOIN notice_refs b USING(ref)
                   JOIN notices k ON k.id=b.id WHERE a.id=n.id AND k.source='KEV')'''):
        marker='urgentPatch.'+key
        active.add(marker)
        fingerprint=hashlib.sha256(json.dumps([revision,product,version]).encode()).hexdigest()
        if setting(db,marker)!=fingerprint:
            emit(db,'patch',key,'KEV 등재 · 영향 확인된 패치의 대응 상태를 검토하세요.')
            put(db,marker,fingerprint)
    for marker, in db.execute("SELECT key FROM settings WHERE key GLOB 'urgentPatch.*'").fetchall():
        if marker not in active:
            db.execute('DELETE FROM settings WHERE key=?',(marker,))
            emit(db,'patch',marker.split('.')[1],'긴급 검토 조건 변경 · 최신 판정과 원문을 확인하세요.',False)


def refresh_evidence(db):
    for key, in db.execute("SELECT id FROM notices JOIN settings ON settings.key='evidence.'||notices.id WHERE settings.value!=''"):
        try:
            evidence(db,key)
        except (OSError,ValueError):
            emit(db,'evidence',key,'공지 판본 갱신 실패 · 자료 연결 확인 필요')


def dispatch(db,action,r):
    if not isinstance(r,dict):
        raise ValueError('요청 형식을 확인하세요.')
    if action in recovery.ACTIONS:
        # R38 O01/O02: cause report and the guarded recovery live in incident_recovery.py.
        return recovery.dispatch(db,action,r)
    out={'rows':[],'message':''}
    if action in ('probe','host'):
        role=r['role']
        if action=='probe':
            data=read_snapshot(db,role)
        else:
            observed,data=stored_snapshot(db,role)
            if not data:
                message='저장된 관측을 읽을 수 없습니다.' if observed is not None else '저장된 관측이 없습니다.'
                return dict(rows=[],message=message+' 상태를 확인하세요.')
        return dict(data,message=data['observed']+' · '+data['coverage'])
    if action=='evidence':
        evidence(db,r['id'])
        out['message']=str(ROOT/'SecurityBulletins')
        return out
    if action in ('notices','add','sync','review','watch','history'):
        if action=='history':
            for rev,body,seen in db.execute('SELECT revision,body,seen FROM versions WHERE id=? ORDER BY rowid DESC LIMIT 30',(r['id'],)):
                title,url,stamp,refs=json.loads(body)
                out['rows'].append(dict(title=title,id=rev+str(seen),status=stamp,detail=refs+' · '+rev[:12],url=url,warning=False))
            return out
        if action=='add':
            n=notices.store(db,[notices.normalize(r['source'],r['title'],r['url'],r.get('stamp',''))])
            out['message']='원문 링크 등록' if n else '이미 등록된 판본'
        if action=='sync':
            out['message']=notices.sync(db,r['source'])
        if action in ('add','sync'):
            refresh_evidence(db)
        if action=='watch':
            if not notices.SOURCES[r['source']][0]:
                raise ValueError('직접 등록 전용입니다.')
            put(db,'watch.'+r['source'],'1' if r['enabled'] else '0')
        if action=='review':
            notices.review(db,r)
        if action in ('sync','add','review'):
            alert_patches(db)
        out['rows']=notices.listing(db,r)
        out['sources']=[dict(id=s,automatic=bool(v[0]),watch=setting(db,'watch.'+s)=='1',
                              result=(db.execute('SELECT CASE WHEN error!=\'\' THEN error ELSE datetime(success,\'unixepoch\',\'localtime\') END FROM feeds WHERE source=?',(s,)).fetchone() or ['미수집'])[0]) for s,v in notices.SOURCES.items()]
        return out
    if action=='policy':
        out['message']=decide(r)
        return out
    if action=='record':
        if not emit(db,r.get('source'),r.get('key'),r.get('title'),r.get('urgent')):
            return out
    elif action=='ack':
        if not valid_event_count(r.get('id'),r.get('count')):
            raise ValueError('확인할 사건과 누적 횟수를 확인하세요.')
        db.execute('UPDATE events SET ack=1 WHERE id=? AND total=?',(r['id'],r['count']))
    elif action=='delivered':
        accept_delivery(db,r)
        return out
    elif action=='remove':
        db.execute('DELETE FROM logs WHERE id=?',(r['id'],))
        clear_log_state(db,r['id'])
    elif action=='register':
        register_log(db,r)
    elif action not in ('events','tick'):
        raise ValueError('지원하지 않는 동작')
    if action in ('tick','register'):
        if not db.in_transaction:
            db.execute('BEGIN IMMEDIATE')
        for entry in db.execute('SELECT * FROM logs').fetchall():
            inspect_log(db,entry)
        if action=='tick':
            put(db,'logCheck',str(int(time.time())))
            put(db,'logWorker','백그라운드' if r.get('background') else '앱')
        db.commit()
        if action=='tick' and not r.get('background'):
            for source in notices.SOURCES:
                if setting(db,'watch.'+source)=='1':
                    due=db.execute('SELECT due FROM feeds WHERE source=?',(source,)).fetchone()
                    if not due or due[0]<=time.time():
                        try:
                            notices.sync(db,source)
                            refresh_evidence(db)
                            alert_patches(db)
                        except ValueError:
                            emit(db,'feed',hashlib.sha256(source.encode()).hexdigest()[:16],'공개 보안공지 수집 지연',False)
                        break
    if action=='tick' and 'routes' in r:
        out['deliveries']=claim_deliveries(db,r['routes'])
        return out
    deferred=db.execute('SELECT count(DISTINCT event) FROM delivery WHERE attempts>=3 AND accepted=0').fetchone()[0]
    return dict(rows=events(db,action=='tick'),assets=logs(db),message=out['message'],
                deferred=deferred,heartbeat=monitoring_status(db))


if __name__=='__main__':
    try:
        with database() as connection:
            result=dispatch(connection,sys.argv[1],json.load(sys.stdin))
        print(json.dumps(result,ensure_ascii=False))
    except (OSError,sqlite3.Error,subprocess.SubprocessError,KeyError,IndexError,TypeError,RuntimeError) as error:
        sys.exit('자료를 읽지 못했습니다. 입력·파일 권한·연결을 확인하세요. '+type(error).__name__)
    except ValueError as error:
        sys.exit(str(error) if str(error) and str(error)[0].isascii()==False else '입력 형식 또는 주소를 확인하세요.')
