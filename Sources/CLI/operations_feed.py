"""Private status, incident and publisher database. All changes use named actions."""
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
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT);''')
    notices.schema(db)
    return db


def setting(db,key,default=''):
    return (db.execute('SELECT value FROM settings WHERE key=?',(key,)).fetchone() or (default,))[0]


def put(db,key,value):
    db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)',(key,value))


def emit(db,source,key,title,urgent=True):
    if not IDENT.fullmatch(source) or not IDENT.fullmatch(key) or not 0<len(title)<=160:
        raise ValueError('사건 식별자 또는 제목을 확인하세요.')
    now=int(time.time())
    db.execute('''INSERT INTO events VALUES(?,?,?,?,1,?,0,0)
        ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,total=events.total+1,title=excluded.title,
        sent=CASE WHEN events.ack=1 OR excluded.urgent>events.urgent THEN 0 ELSE events.sent END,
        urgent=excluded.urgent,ack=0''',(source+'.'+key,title,now,now,bool(urgent)))
    db.execute('DELETE FROM events WHERE updated<?',(now-30*86400,))


def record(source,key,title,urgent=True):
    with database() as db:
        emit(db,source,key,title,urgent)


def events(db,unsent=False):
    sql='SELECT id,title,updated,total,urgent,ack FROM events '
    if unsent:
        sql+='WHERE sent=0 AND ack=0 '
    return [dict(id=i,title=t,detail=f'{time.strftime("%m-%d %H:%M",time.localtime(u))} · 누적 {n}회',
                 status='확인함' if ack else '긴급' if urgent else '일반',warning=bool(urgent and not ack),count=n)
            for i,t,u,n,urgent,ack in db.execute(sql+'ORDER BY ack,urgent DESC,updated DESC LIMIT 100')]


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
    old=db.execute('SELECT observed,data FROM hosts WHERE id=?',(role,)).fetchone()
    if old and old[0]>=data['observed']:
        raise ValueError('이전 시각의 관측입니다. 기기 시간을 확인하세요.')
    previous={r['id']:r for r in json.loads(old[1])['rows']} if old else {}
    for row in data['rows']:
        if row['warning'] and not previous.get(row['id'],{}).get('warning'):
            emit(db,role,hashlib.sha256(row['id'].encode()).hexdigest()[:24],'서비스 직전 실행 오류 · 상태 재확인 필요',False)
    db.execute('INSERT OR REPLACE INTO hosts VALUES(?,?,?)',(role,data['observed'],json.dumps(data)))
    return data


def inspect_log(db,entry):
    key,path,kind,identity,pos,stamp,seen,received,errors,interval=entry
    now=int(time.time())
    status='수집 중'
    try:
        with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as stream:
            info=os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode):
                raise ValueError('일반 파일만 선택하세요.')
            current=f'{info.st_dev}:{info.st_ino}'
            if identity and identity!=current:
                put(db,'status.'+key,'파일 교체 · 재등록 필요')
                if setting(db,'changed.'+key)!=current:
                    emit(db,'rotation',key,'로그 원본 변경 · 재등록 필요')
                    put(db,'changed.'+key,current)
                return
            if not identity or info.st_size<pos:
                if identity:
                    emit(db,'rotation',key,'로그 순환 · 이전 파일의 마지막 구간 확인 필요',False)
                pos=0
            stream.seek(pos)
            lines=stream.read(1024*1024)
            end=lines.rfind(b'\n')+1
            if not end and len(lines)==1024*1024:
                status='레코드 크기 제한 초과'
            recent=0
            for line in lines[:end].splitlines():
                if not line.strip():
                    continue
                # Retain counters and fixed event types, never log text or account identifiers.
                text=line.decode('utf-8','replace')
                if kind=='syslog':
                    valid=re.match(r'^(?:<\d{1,3}>|[A-Z][a-z]{2}\s+\d+\s+\d\d:|\d{4}-\d\d-\d\d[T ])',text)
                elif kind=='activity':
                    valid=re.search(r'(?:CPU|%idle|%user|\d\d:\d\d:\d\d|Average:)',text)
                else:
                    try:
                        obj=json.loads(text)
                        valid=isinstance(obj,dict) and any(k in obj for k in ('event','eventID','eventMessage','message'))
                    except ValueError:
                        valid=False
                if not valid:
                    errors+=1
                    recent+=1
                    continue
                seen=now
                received+=1
                if kind!='activity' and re.search('audit (?:disabled|stopped)|privilege granted|administrator added|감사 중단',text,re.I):
                    emit(db,'audit',key,'감사 또는 관리자 권한 변경 신호 · 확인 필요')
            if recent:
                status='형식 오류'
            elif not end and now-(seen or stamp)>2*interval:
                status='무활동 · 원천 확인 필요'
            if not seen and not end and status=='수집 중':
                status='레코드 대기'
            pos+=end
            identity=current
    except OSError:
        status='접근 제한·연결 끊김'
    db.execute('UPDATE logs SET identity=?,pos=?,seen=?,received=?,errors=? WHERE id=?',
               (identity,pos,seen,received,errors,key))
    prior=setting(db,'status.'+key)
    if prior!=status:
        if status not in ('수집 중','레코드 대기'):
            emit(db,'collector',key,'로그 수집 · '+status,status!='무활동 · 원천 확인 필요')
        elif prior:
            emit(db,'collector',key,'로그 수집 재개',False)
        put(db,'status.'+key,status)


def register_log(db,r):
    path=Path(r['path'])
    kind=r['kind']
    if (not path.is_absolute() or path.is_symlink() or not path.is_file() or
            kind not in ('syslog','audit','activity','unified')):
        raise ValueError('승인된 로그 파일과 형식을 선택하세요.')
    path=str(path.resolve(strict=True))
    key=hashlib.sha256(path.encode()).hexdigest()[:20]
    info=os.stat(path,follow_symlinks=False)
    db.execute('INSERT OR IGNORE INTO logs VALUES(?,?,?,?,?,?,?,?,?,?)',
               (key,path,kind,f'{info.st_dev}:{info.st_ino}',0,int(time.time()),0,0,0,max(60,min(int(r['interval']),86400))))


def logs(db):
    rows=[]
    for key,path,kind,identity,pos,stamp,seen,n,e,interval in db.execute('SELECT * FROM logs'):
        state=setting(db,'status.'+key,'대기')
        last=time.strftime('%m-%d %H:%M',time.localtime(seen)) if seen else '없음'
        rows.append(dict(id=key,title=kind+' · '+Path(path).name,status=state,
                         detail=f'확인 {n} · 형식 오류 {e} · 마지막 수신 {last} · {pos} B · 예상 주기 {interval}초',warning=state!='수집 중'))
    return rows


def address(text):
    addr=ipaddress.ip_address(text.strip())
    return getattr(addr,'ipv4_mapped',None) or addr


def decide(r):
    target=address(r['address'])
    deny=[ipaddress.ip_network(x.strip()) for x in r['deny'].split(',') if x.strip()]
    permit=[ipaddress.ip_network(x.strip()) for x in r['permit'].split(',') if x.strip()]
    if any(a.overlaps(b) for a in deny for b in permit):
        raise ValueError('허용 예외와 차단 대역이 겹칩니다.')
    allowed={x.upper() for x in r['countries'].replace(',',' ').split()}
    blocked={x.upper() for x in r['blocked'].replace(',',' ').split()}
    country=r.get('country','').strip().upper()
    if allowed & blocked or any(not re.fullmatch('[A-Z]{2}',code) for code in (allowed|blocked|({country} if country else set()))):
        raise ValueError('국가 코드는 중복되지 않는 영문 두 자리로 지정하세요.')
    if any(target in net for net in deny):
        return '차단 · 명시한 IP 대역'
    if not target.is_global:
        return '별도 검토 · 사설·예약 주소는 국가 추정 제외'
    if any(target in net for net in permit) and int(r.get('until',0))>time.time():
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


def refresh_evidence(db):
    for key, in db.execute("SELECT id FROM notices JOIN settings ON settings.key='evidence.'||notices.id WHERE settings.value!=''"):
        try:
            evidence(db,key)
        except (OSError,ValueError):
            emit(db,'evidence',key,'공지 판본 갱신 실패 · 자료 연결 확인 필요')


def dispatch(db,action,r):
    out={'rows':[],'message':''}
    if action in ('probe','host'):
        role=r['role']
        if action=='probe':
            data=read_snapshot(db,role)
        else:
            old=db.execute('SELECT data FROM hosts WHERE id=?',(role,)).fetchone()
            if not old:
                return dict(rows=[],message='저장된 관측이 없습니다. 상태를 확인하세요.')
            data=json.loads(old[0])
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
            row=db.execute('SELECT revision FROM notices WHERE id=?',(r['id'],)).fetchone()
            if not row or row[0]!=r['revision'] or r['verdict'] not in ('근거 부족','영향 확인','영향 없음','판정 충돌','재검증 필요','검증 완료') or not r['note'].strip():
                raise ValueError('판본과 판단 근거를 확인하세요.')
            db.execute('INSERT OR REPLACE INTO reviews VALUES(?,?,?,?)',(r['id'],row[0],r['verdict'],r['note'][:500]))
        out['rows']=notices.listing(db,r)
        out['sources']=[dict(id=s,automatic=bool(v[0]),watch=setting(db,'watch.'+s)=='1',
                              result=(db.execute('SELECT CASE WHEN error!=\'\' THEN error ELSE datetime(success,\'unixepoch\',\'localtime\') END FROM feeds WHERE source=?',(s,)).fetchone() or ['미수집'])[0]) for s,v in notices.SOURCES.items()]
        return out
    if action=='policy':
        out['message']=decide(r)
        return out
    if action=='record':
        if r['source']=='ntfy' and db.execute('SELECT 1 FROM events WHERE id=?',('ntfy.'+r['key'],)).fetchone():
            return out
        emit(db,r['source'],r['key'],r['title'],r['urgent'])
    elif action=='ack':
        db.execute('UPDATE events SET ack=1 WHERE id=? AND total=?',(r['id'],r['count']))
    elif action=='delivered':
        for i,n in r['counts'].items():
            db.execute('UPDATE events SET sent=1 WHERE id=? AND total=?',(i,n))
    elif action=='remove':
        db.execute('DELETE FROM logs WHERE id=?',(r['id'],))
        db.execute('DELETE FROM settings WHERE key IN (?,?)',('status.'+r['id'],'changed.'+r['id']))
    elif action=='register':
        register_log(db,r)
    elif action not in ('events','tick'):
        raise ValueError('지원하지 않는 동작')
    if action in ('tick','register'):
        if not db.in_transaction:
            db.execute('BEGIN IMMEDIATE')
        for entry in db.execute('SELECT * FROM logs').fetchall():
            inspect_log(db,entry)
        db.commit()
        if action=='tick':
            for source in notices.SOURCES:
                if setting(db,'watch.'+source)=='1':
                    due=db.execute('SELECT due FROM feeds WHERE source=?',(source,)).fetchone()
                    if not due or due[0]<=time.time():
                        try:
                            notices.sync(db,source)
                            refresh_evidence(db)
                        except ValueError:
                            emit(db,'feed',hashlib.sha256(source.encode()).hexdigest()[:16],'공개 보안공지 수집 지연',False)
                        break
    return dict(rows=events(db,action=='tick'),assets=logs(db),message=out['message'])


if __name__=='__main__':
    try:
        with database() as connection:
            result=dispatch(connection,sys.argv[1],json.load(sys.stdin))
        print(json.dumps(result,ensure_ascii=False))
    except (OSError,sqlite3.Error,subprocess.SubprocessError,KeyError,IndexError,TypeError,RuntimeError) as error:
        sys.exit('자료를 읽지 못했습니다. 입력·파일 권한·연결을 확인하세요. '+type(error).__name__)
    except ValueError as error:
        sys.exit(str(error) if str(error) and str(error)[0].isascii()==False else '입력 형식 또는 주소를 확인하세요.')
