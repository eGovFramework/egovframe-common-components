"""R38 O01/O02: incident cause separation and one guarded, receipt-backed recovery.

Local SQLite only. Nothing here changes system settings, protection or firewall state, remote hosts,
log sources or user data. The only recovery is the app's own `retry` semantics (release a stalled
notification delivery hold), made scoped, reviewable, separately approved, verified, restorable and
once-only. A review never writes; an approval is bound to action + target + revision + diff + scope +
expiry and the target is read again inside the write lock right before applying.
"""
import datetime
import hashlib
import json
import os
import re
import sqlite3
import time

ACTIONS=('incident-report','recovery-plan','recovery-apply','recovery-lookup','recovery-rollback','recovery-export')
KIND='delivery-retry'
STALE=120
LIFETIME=300
MAX_SCOPE=200
SHOWN=50
ROUTES={'local':'macOS 알림','ntfy':'ntfy'}
HOSTS={'local':'이 Mac','home':'원격 서비스','brain':'원격 추론'}
QUIET='무활동 · 원천 확인 필요'
PROTECTION=('FileVault','SIP','Gatekeeper','방화벽')
FAULT_BASIS={
    '접근 제한·연결 끊김':'파일 권한과 경로(외장·네트워크 볼륨 연결)를 확인하세요. 열 수 있게 되면 다음 수집에서 이 상태가 사라지고 수집기 확인 시각이 갱신됩니다.',
    '파일 교체 · 재등록 필요':'원본 파일이 교체되었습니다(로그 순환 등). 새 파일이 의도한 로그인지 확인한 뒤 로그 파일 등록에서 다시 선택하세요. 이 앱은 자동으로 재등록하지 않습니다.',
    '레코드 크기 제한 초과':'한 줄이 제한을 넘습니다. 원천 장비의 출력 형식을 확인하세요. 다음 수집에서 폐기 건수가 늘지 않아야 합니다.',
    '형식 오류':'선택한 입력 형식이 파일과 맞는지 확인하세요. 형식을 바꾸려면 등록 해제 후 다시 등록하세요. 새 정상 레코드가 수신되고 형식 오류 건수가 늘지 않아야 오류가 해제됩니다.',
}
COLLECTOR_FAULTS=tuple(FAULT_BASIS)
QUIET_BASIS='수집기는 파일을 읽었지만 새 레코드가 없습니다. 원천 장비에서 시험 로그 한 줄을 보내 확인 건수가 늘면 원천은 살아 있고, 늘지 않으면 수집 경로를 점검하세요.'
WORKER_BASIS='수집 예약과 권한을 확인한 뒤 수집기 확인 시각이 새로 갱신되는지 보세요. 갱신되면 수집기는 살아 있고, 갱신되지 않으면 계속 중단입니다.'
STATES={
    'started':'결과 미확인 · 조회 대기',
    'applied':'적용됨 · 전달 접수 대기',
    'resolved':'해결 · 전달 접수 확인',
    'failed':'재시도 실패 · 경로 점검 필요',
    'closed':'확인 처리됨 · 전달 미검증',
    'rolled_back':'원복됨',
    'cancelled':'차단됨 · 실행되지 않음',
    'not_applied':'적용되지 않음 확인',
}
COLUMNS=('ticket','kind','state','revision','scope_hash','created','updated','expires','snapshot','snapshot_hash','after_revision','detail')
SELECT_RECEIPT='SELECT '+','.join(COLUMNS)+' FROM recovery_receipts '


def schema(db):
    db.executescript('''CREATE TABLE IF NOT EXISTS recovery_receipts(
        ticket TEXT PRIMARY KEY,kind TEXT NOT NULL,state TEXT NOT NULL,revision TEXT,scope_hash TEXT,
        created INTEGER,updated INTEGER,expires INTEGER,before_json TEXT,after_json TEXT,
        snapshot TEXT,snapshot_hash TEXT,after_revision TEXT,detail TEXT);
        CREATE TABLE IF NOT EXISTS recovery_targets(
            generation INTEGER PRIMARY KEY,ticket TEXT NOT NULL,event TEXT NOT NULL,route TEXT NOT NULL,
            state TEXT NOT NULL,UNIQUE(ticket,route,event));
        CREATE INDEX IF NOT EXISTS recovery_history ON recovery_targets(event,route);
        CREATE UNIQUE INDEX IF NOT EXISTS recovery_owner ON recovery_targets(event,route) WHERE state='pending';
        CREATE TRIGGER IF NOT EXISTS close_deleted_recovery AFTER DELETE ON events
            BEGIN UPDATE recovery_targets SET state='closed' WHERE event=old.id AND state='pending'; END;
        CREATE TRIGGER IF NOT EXISTS close_changed_recovery AFTER UPDATE ON events
            WHEN new.ack=1 OR new.sent=1 OR new.total!=old.total OR new.urgent>old.urgent
            BEGIN UPDATE recovery_targets SET state='closed' WHERE event=new.id AND state='pending'; END;''')


class _Stop(Exception):
    """Leave the write lock without changing anything. `record` is a terminal receipt written afterwards."""
    def __init__(self,result,record=None):
        super().__init__(result.get('message',''))
        self.result=result
        self.record=record


def _setting(db,key):
    row=db.execute('SELECT value FROM settings WHERE key=?',(key,)).fetchone()
    return row[0] if row else ''


def _int(value):
    try:
        return int(value)
    except (TypeError,ValueError):
        return 0


def _clock(stamp):
    return time.strftime('%Y-%m-%d %H:%M:%S',time.localtime(stamp)) if stamp else '기록 없음'


def _iso(text):
    try:
        return int(datetime.datetime.fromisoformat(str(text)).timestamp())
    except (ValueError,OverflowError,OSError):
        return 0


def _digest(value):
    body=json.dumps(value,sort_keys=True,separators=(',',':'),ensure_ascii=False)
    return hashlib.sha256(body.encode()).hexdigest()[:32]


def _block(code,message):
    return dict(code=code,message=message)


def _check(name,ok,text):
    return dict(name=name,ok=bool(ok),text=text)


def _result(status,message,**more):
    out=dict(status=status,message=message)
    out.update(more)
    return out


def _ident(value):
    if not isinstance(value,str) or not re.fullmatch('[0-9a-f]{32}',value):
        raise ValueError('요청 식별자를 확인하세요.')
    return value


def _text(r,key):
    value=r.get(key)
    return value[:64] if isinstance(value,str) else ''


def _quiet_rollback(db):
    try:
        db.rollback()
        return True
    except sqlite3.Error:
        return False


def _worker(db,now):
    last=_int(_setting(db,'logCheck'))
    return last,(not last or now-last>STALE or now<last)


def _cause(cid,category,label,observed,evidence,basis,related=(),recovery=None,only=False,reason=''):
    return dict(id=cid,category=category,label=label,observedAt=int(observed or 0),observedText=_clock(observed),
                evidence=[str(line) for line in evidence],basis=basis,related=list(related)[:8],
                recovery=recovery,diagnosisOnly=only,reason=reason)


def _receipts(db,limit):
    rows=db.execute(SELECT_RECEIPT+'ORDER BY updated DESC,created DESC LIMIT ?',(limit,)).fetchall()
    return [_shape(dict(zip(COLUMNS,row))) for row in rows]


def report(db,now):
    """Separate quiet source, stopped collector, failed delivery and service/protection findings.
    Reads only what is already stored; it never probes, writes or marks anything resolved."""
    last,stale=_worker(db,now)
    logs=db.execute('SELECT id,kind,seen,received,errors,interval FROM logs ORDER BY id').fetchall()
    found=[]
    held=0
    for key,kind,seen,received,errors,interval in logs:
        state=_setting(db,'status.'+key)
        checked=_int(_setting(db,'checked.'+key))
        if state in COLLECTOR_FAULTS:
            found.append(_cause('collector.'+key,'collector','로그 수집 중단 · '+state,checked or seen,
                [f'형식 {kind} · 상태 {state}',f'마지막 정상 수집기 확인 {_clock(checked)}',
                 f'마지막 정상 레코드 수신 {_clock(seen)}',f'확인 {received}건 · 형식 오류 {errors}건'],
                FAULT_BASIS[state],related=['collector.'+key],only=True,
                reason='원본 로그와 등록 정보는 자동으로 바꾸지 않습니다. 원인을 확인한 뒤 직접 다시 등록하세요.'))
        elif state==QUIET:
            if stale:
                held+=1
            else:
                found.append(_cause('quiet.'+key,'quiet','조용함 · 새 레코드 없음',seen,
                    [f'형식 {kind} · 마지막 정상 레코드 수신 {_clock(seen)}',f'수집기 확인 {_clock(checked)} (정상 확인됨)',
                     f'예상 주기 {interval}초 · 확인 {received}건 · 형식 오류 {errors}건'],
                    QUIET_BASIS,related=['collector.'+key],only=True,
                    reason='원천이 조용한 것은 이쪽에서 고칠 수 있는 장애가 아닙니다. 원천 확인과 내보내기만 제공합니다.'))
    if stale and (last or logs):
        evidence=[f'마지막 수집기 확인 {_clock(last)}',f'{STALE}초 안에 확인되지 않음',
                  f'등록된 로그 {len(logs)}건 · 작업자 {_setting(db,"logWorker") or "알 수 없음"}']
        if held:
            evidence.append(f'무활동으로 표시된 {held}건은 확인이 오래되어 판단을 보류')
        found.insert(0,_cause('collector.worker','collector','수집기 확인 지연' if last else '수집기 확인 기록 없음',last,
                              evidence,WORKER_BASIS,only=True,
                              reason='수집 예약·권한은 시스템 설정이므로 이 앱이 바꾸지 않습니다. 진단과 내보내기만 제공합니다.'))
    stalled=db.execute('SELECT event,route,attempts,due FROM delivery WHERE accepted=0 AND attempts>=3 ORDER BY route,event').fetchall()
    accepted=dict(db.execute('SELECT route,count(*) FROM delivery WHERE accepted=1 GROUP BY route').fetchall())
    for route in sorted({row[1] for row in stalled}):
        mine=[row for row in stalled if row[1]==route]
        try:
            offer=assess(db,dict(kind=KIND,route=route,role='local'),now)
        except ValueError:
            offer=dict(status='blocked',blockers=[_block('unknown-route','알 수 없는 알림 경로라 복구를 열 수 없습니다.')])
        attempted=_int(_setting(db,'delivery.attempt.'+route))
        delivered=_int(_setting(db,'delivery.accepted.'+route))
        evidence=[f'전달 보류 {len(mine)}건 · 시도 3회 이상 · 자동 재시도 중단',
                  f'이 경로의 마지막 시도 {_clock(attempted)}',
                  f'남은 접수 기록 {accepted.get(route,0)}건 · 이 경로의 마지막 접수 {_clock(delivered)}',
                  '알림이 닿지 않은 것은 서비스 장애의 증거가 아닙니다.']
        if route=='ntfy':
            evidence.append('ntfy 서버 쪽 상태는 외부이므로 진단만 가능합니다.')
        found.append(_cause('delivery.'+route,'delivery',f'알림 전달 실패 · {ROUTES.get(route,route)}',
            max(row[3] for row in mine)-300,evidence,
            '다른 경로가 접수됐는지 비교하세요. 다른 경로는 접수되고 이 경로만 실패하면 경로 설정이나 대상 서버 문제입니다.',
            related=[row[0] for row in mine],
            recovery=dict(kind=KIND,route=route,available=offer['status']=='ready',
                          reasons=[b['message'] for b in offer['blockers']]),
            reason=''))
    for role,observed,data in db.execute('SELECT id,observed,data FROM hosts ORDER BY id').fetchall():
        try:
            snap=json.loads(data)
        except ValueError:
            continue
        if not isinstance(snap,dict):
            continue
        when=_iso(observed)
        name=HOSTS.get(role,str(role))
        rows=[x for x in snap.get('rows',[]) if isinstance(x,dict)] if isinstance(snap.get('rows'),list) else []
        assets=[x for x in snap.get('assets',[]) if isinstance(x,dict)] if isinstance(snap.get('assets'),list) else []
        bad=[x for x in rows if x.get('warning')]
        if bad:
            found.append(_cause('service.'+role,'service',f'{name} · 직전 실행 오류 {len(bad)}건',when,
                [f'관측 시각 {_clock(when)} (마지막 관측값)']+[f'{str(x.get("title","?"))[:80]} · {str(x.get("status",""))[:40]}' for x in bad[:5]]
                +[str(snap.get('coverage',''))[:200]],
                '직전 종료 오류는 현재 장애가 아닙니다. 상태 확인으로 새로 관측해 실행 여부와 응답을 따로 확인하세요.',
                related=[str(x.get('id',''))[:80] for x in bad],only=True,
                reason='서비스 재시작·설정 변경은 이 앱의 허용 복구가 아닙니다. 진단과 내보내기만 제공합니다.'))
        weak=[x for x in assets if x.get('id') in PROTECTION and x.get('warning')]
        if weak:
            found.append(_cause('protection.'+role,'protection',f'{name} · 보호 설정 확인 필요 {len(weak)}건',when,
                [f'관측 시각 {_clock(when)} (마지막 관측값)']+[f'{str(x.get("title",""))[:40]} · {str(x.get("status",""))[:80]}' for x in weak],
                '시스템 설정에서 직접 확인하세요. 값이 바뀌면 다음 상태 확인에서 달라진 관측이 보여야 합니다.',
                related=[str(x.get('id',''))[:40] for x in weak],only=True,
                reason='보호·방화벽 설정은 변경하지 않습니다. 진단과 내보내기만 제공합니다.'))
    outside=db.execute("SELECT id,updated,total FROM events WHERE ack=0 AND (id LIKE 'feed.%' OR id LIKE 'evidence.%') ORDER BY updated DESC LIMIT 20").fetchall()
    if outside:
        found.append(_cause('external.feed','external',f'외부 공개 자료 수집 지연 {len(outside)}건',outside[0][1],
            [f'{row[0]} · 최근 {_clock(row[1])} · 누적 {row[2]}회' for row in outside[:5]],
            '공식 사이트에 직접 접속해 응답을 확인하세요. 접속은 되는데 수집만 실패하면 이쪽 조회 범위를 점검하세요.',
            related=[row[0] for row in outside],only=True,
            reason='외부 서비스는 진단만 합니다.'))
    return dict(observedAt=now,observedText=_clock(now),
                collector=dict(lastCheck=last,lastCheckText=_clock(last),worker=_setting(db,'logWorker'),stale=stale),
                causes=found,receipts=_receipts(db,20),
                notes=['알림을 받았다는 사실은 서비스 회복의 증거가 아닙니다. 재검사 전에는 해결로 표시하지 않습니다.',
                       '관측 시각은 저장된 마지막 값입니다. 현재 상태는 상태 확인으로 새로 관측하세요.'])


def _writable(db):
    try:
        path=db.execute('PRAGMA database_list').fetchone()[2]
        return bool(path) and os.access(path,os.W_OK) and os.access(os.path.dirname(path),os.W_OK)
    except (sqlite3.Error,IndexError,TypeError):
        return False


def _backup_ready(db):
    try:
        db.execute('SELECT count(*) FROM recovery_receipts').fetchone()
        return True
    except sqlite3.Error:
        return False


def _scope(db,route):
    sql='''SELECT d.event,d.route,d.attempts,d.due,e.id,
               (SELECT max(generation) FROM recovery_targets WHERE event=d.event AND route=d.route)
           FROM delivery d LEFT JOIN events e ON e.id=d.event
           WHERE d.accepted=0 AND d.attempts>=3'''
    args=()
    if route:
        sql+=' AND d.route=?'
        args=(route,)
    return db.execute(sql+' ORDER BY d.route,d.event LIMIT ?',args+(MAX_SCOPE+1,)).fetchall()


def _pairs_state(db,pairs):
    rows=[]
    for event,route in pairs:
        row=db.execute('SELECT attempts,due,accepted FROM delivery WHERE event=? AND route=?',(event,route)).fetchone()
        rows.append([event,route]+(list(row) if row else [None]))
    events=[]
    for event in sorted({pair[0] for pair in pairs}):
        row=db.execute('SELECT total,urgent,ack,sent FROM events WHERE id=?',(event,)).fetchone()
        events.append([event]+(list(row) if row else [None]))
    return rows,events


def _ticket(route,revision,scope,expires):
    return _digest([KIND+'/1',route,revision,scope,int(expires)])


def assess(db,r,now):
    """Read-only. Re-derives target, revision, diff and blockers from the current store."""
    if r.get('kind')!=KIND:
        raise ValueError('지원하지 않는 복구 동작입니다.')
    route=r.get('route') or ''
    role=r.get('role') or 'local'
    if route not in ('','local','ntfy') or not isinstance(role,str):
        raise ValueError('알림 경로를 확인하세요.')
    blockers=[]
    if role!='local':
        blockers.append(_block('remote-diagnosis-only','원격 기기·외부 서비스는 진단과 내보내기만 제공합니다.'))
    rows=_scope(db,route)
    if len(rows)>MAX_SCOPE:
        blockers.append(_block('scope-too-wide',f'대상이 {MAX_SCOPE}건을 넘어 한 번에 검토할 수 없습니다. 경로별로 나눠 확인하세요.'))
        rows=rows[:MAX_SCOPE]
    pairs=[[row[0],row[1]] for row in rows]
    if any(row[4] is None for row in rows):
        blockers.append(_block('no-prior-version','원본 사건이 없어 이전 판본을 확인할 수 없습니다.'))
    if pairs:
        if any(row[3]>now for row in rows):
            blockers.append(_block('delivery-in-flight','마지막 전송의 응답 대기 중입니다. 기한 뒤 다시 조회하세요.'))
        for event,route_ in pairs:
            # An acceptance arriving from another route while this one is released could mark the event sent early.
            if db.execute('SELECT 1 FROM delivery WHERE event=? AND route!=? AND accepted=0 AND attempts<3',(event,route_)).fetchone():
                blockers.append(_block('delivery-in-flight','다른 경로의 전달이 진행 중입니다. 접수 결과가 나온 뒤 다시 검토하세요.'))
                break
        if _worker(db,now)[1]:
            blockers.append(_block('collector-stale','수집기 확인이 오래되어 재시도 결과를 검증할 수 없습니다. 수집기 상태부터 확인하세요.'))
        if db.execute("SELECT 1 FROM recovery_receipts WHERE kind=? AND state='started'",(KIND,)).fetchone():
            blockers.append(_block('unconfirmed-receipt','결과가 확인되지 않은 이전 복구가 있습니다. 영수증을 먼저 조회하세요.'))
        if not _writable(db):
            blockers.append(_block('management-path','저장소에 쓸 수 없어 관리 경로가 끊긴 상태입니다. 관찰과 내보내기만 가능합니다.'))
        if not _backup_ready(db):
            blockers.append(_block('backup-missing','이전 값을 보관할 수 없어 복구를 승인할 수 없습니다.'))
    revision=_digest(_pairs_state(db,pairs))
    # A fresh hold can have identical values and even the same clock second as the last one.
    # Bind approval to the last generation of each pair, including rolled-back generations.
    scope=_digest([(row[0],row[1],row[5]) for row in rows])
    expires=now+LIFETIME
    diff=[]
    for event,rt,attempts,due,known,generation in rows:
        title=db.execute('SELECT title FROM events WHERE id=?',(event,)).fetchone()
        diff.append(dict(event=event,title=(title[0] if title else '원본 사건 없음')[:80],route=rt,routeText=ROUTES.get(rt,rt),
                         before=f'시도 {attempts}회 · 자동 재시도 중단',after='보류 해제 · 다음 수집에서 재시도'))
    count=len(pairs)
    label=ROUTES.get(route,'모든 경로')
    if not pairs:
        status,message='nothing','복구할 전달 실패 항목이 없습니다.'
    elif blockers:
        status,message='blocked','차단됨 · '+blockers[0]['message']
    else:
        status,message='ready','변경 전 차이를 확인하고 별도로 승인하세요. 아직 아무것도 바꾸지 않았습니다.'
    return dict(status=status,message=message,kind=KIND,route=route,role=role,ticket=_ticket(route,revision,scope,expires),
                revision=revision,scopeHash=scope,expiresAt=expires,expiresText=_clock(expires),observedAt=now,
                observedText=_clock(now),count=count,diff=diff[:SHOWN],omitted=max(0,len(diff)-SHOWN),blockers=blockers,
                rehearsal=dict(target=f'알림 전달 실패 {count}건 · {label}',
                               change='전달 보류를 해제해 다음 수집 때 켜진 경로로만 다시 시도합니다. 사건 확인·로그 원본·알림 설정은 바꾸지 않습니다.',
                               before=f'{count}건이 시도 3회 이상으로 자동 재시도가 중단됨',
                               after=f'{count}건 보류 해제 · 전달이 접수되기 전에는 해결로 표시하지 않음',
                               recovery='실행 직전 값을 보관하며, 재시도가 시작되기 전이면 영수증에서 별도 승인으로 원복할 수 있습니다.'),
                _pairs=pairs)


def _public(plan):
    return dict((key,value) for key,value in plan.items() if not key.startswith('_'))


def _info(full):
    try:
        info=json.loads(full['detail'] or '{}')
    except ValueError:
        return {}
    return info if isinstance(info,dict) else {}


def _detail(count,route,message,checks):
    return json.dumps(dict(count=count,route=route,message=message,checks=list(checks)),ensure_ascii=False)


def _shape(full):
    info=_info(full)
    return dict(ticket=full['ticket'],kind=full['kind'],state=full['state'],stateText=STATES.get(full['state'],full['state']),
                scopeHash=full['scope_hash'] or '',createdAt=full['created'] or 0,createdText=_clock(full['created']),
                updatedText=_clock(full['updated']),expiresText=_clock(full['expires']),count=_int(info.get('count')),
                route=str(info.get('route','')),message=str(info.get('message','')),
                checks=info.get('checks') if isinstance(info.get('checks'),list) else [])


def _full(db,ticket):
    row=db.execute(SELECT_RECEIPT+'WHERE ticket=?',(ticket,)).fetchone()
    return dict(zip(COLUMNS,row)) if row else None


def _receipt(db,ticket):
    full=_full(db,ticket)
    return _shape(full) if full else None


def _insert(db,ticket,state,now,revision='',scope='',expires=0,before='',snapshot='',digest='',detail='{}',ignore=False):
    db.execute('INSERT '+('OR IGNORE ' if ignore else '')+'INTO recovery_receipts VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
               (ticket,KIND,state,revision,scope,now,now,expires,before,'',snapshot,digest,'',detail))


def _record_closed(db,ticket,r,now,state,message,checks=(),count=0,route=''):
    """Terminal receipt written in its own transaction. INSERT OR IGNORE: a real receipt always wins."""
    try:
        if db.in_transaction:
            db.commit()
        db.execute('BEGIN IMMEDIATE')
        _insert(db,ticket,state,now,revision=_text(r,'revision'),scope=_text(r,'scopeHash'),expires=_int(r.get('expiresAt')),
                detail=_detail(count,route,message,checks),ignore=True)
        db.commit()
    except sqlite3.Error:
        _quiet_rollback(db)
        return None
    return _receipt(db,ticket)


def _transact(db,work):
    """Run work() in one IMMEDIATE transaction. Returns (result, terminal receipt to record or None)."""
    if db.in_transaction:
        db.commit()
    try:
        db.execute('BEGIN IMMEDIATE')
    except sqlite3.Error:
        return _result('blocked','저장소에 쓸 수 없어 실행하지 않았습니다. 관리 경로를 확인하세요.',
                       blockers=[_block('management-path','저장소에 쓸 수 없어 관리 경로가 끊긴 상태입니다.')]),None
    unknown=_result('unknown','결과를 확인하지 못했습니다. 같은 요청을 다시 실행하지 않습니다. 영수증을 조회하세요.')
    try:
        result=work()
    except _Stop as stop:
        return (stop.result if _quiet_rollback(db) else unknown),stop.record
    except sqlite3.Error:
        return (_result('failed','저장소 오류로 변경하지 않았습니다. 새로 검토한 뒤 다시 승인하세요.') if _quiet_rollback(db) else unknown),None
    except BaseException:
        _quiet_rollback(db)
        raise
    try:
        db.commit()
    except sqlite3.Error:
        _quiet_rollback(db)
        return unknown,None
    return result,None


def _verify_applied(db,pairs,now):
    """State, function and service checks right after the change (inside the same transaction)."""
    gone=all(not db.execute('SELECT 1 FROM delivery WHERE event=? AND route=?',(e,r)).fetchone() for e,r in pairs)
    # Same predicate the real collector uses to pick deliveries (operations_feed.events with route).
    eligible=all(db.execute('''SELECT 1 FROM events WHERE id=? AND sent=0 AND ack=0
        AND NOT (?='ntfy' AND id LIKE 'ntfy.%')
        AND NOT EXISTS (SELECT 1 FROM delivery WHERE event=events.id AND route=? AND (accepted=1 OR attempts>=3 OR due>?))''',
        (e,r,r,now)).fetchone() for e,r in pairs)
    last,stale=_worker(db,now)
    checks=[_check('보류 해제 확인',gone,'대상 전달 보류가 모두 해제됨' if gone else '일부 보류가 남아 있음'),
            _check('재시도 대상 선별',eligible,'다음 수집에서 재시도 대상으로 선택됨' if eligible else '재시도 대상이 아닌 항목이 있음'),
            _check('수집기 확인',not stale,f'마지막 확인 {_clock(last)}')]
    return all(item['ok'] for item in checks),checks


def _apply_locked(db,r,ticket,approval,now):
    prior=_receipt(db,ticket)
    if prior:
        raise _Stop(_result('duplicate','이미 처리된 요청입니다. 다시 실행하지 않고 기존 영수증을 보여 줍니다.',receipt=prior))
    current=assess(db,r,now)
    revision=_text(r,'revision')
    scope=_text(r,'scopeHash')
    expires=_int(r.get('expiresAt'))
    route=current['route']
    if ticket!=_ticket(route,revision,scope,expires):
        raise _Stop(_result('invalid','요청 내용이 승인한 내용과 다릅니다. 적용하지 않았습니다. 다시 검토하세요.'))
    if now>=expires or expires>now+LIFETIME:
        raise _Stop(_result('expired','승인 만료 시각이 지나 적용하지 않았습니다. 새 차이를 확인하세요.',plan=_public(current)))
    if current['status']=='nothing' or current['revision']!=revision or current['scopeHash']!=scope:
        raise _Stop(_result('stale','검토한 뒤 대상 상태가 바뀌어 적용하지 않았습니다. 새 차이를 확인하세요.',plan=_public(current)))
    if approval.get('scope')!=scope:
        raise _Stop(_result('needs-approval','승인 범위가 변경 범위와 다릅니다. 적용하지 않았습니다.'))
    if current['blockers']:
        raise _Stop(_result('blocked',current['message'],blockers=current['blockers'],plan=_public(current)))
    pairs=current['_pairs']
    snapshot=[]
    for event,rt in pairs:
        row=db.execute('SELECT attempts,due,accepted FROM delivery WHERE event=? AND route=?',(event,rt)).fetchone()
        if not row:
            raise _Stop(_result('stale','검토한 뒤 대상 상태가 바뀌어 적용하지 않았습니다. 새 차이를 확인하세요.',plan=_public(current)))
        snapshot.append(dict(event=event,route=rt,attempts=row[0],due=row[1],accepted=row[2]))
    digest=_digest(snapshot)
    _insert(db,ticket,'started',now,revision=revision,scope=scope,expires=expires,
            before=json.dumps(current['diff'],ensure_ascii=False),snapshot=json.dumps(snapshot,ensure_ascii=False),
            digest=digest,detail=_detail(len(pairs),route,'적용 중',[]))
    saved=db.execute('SELECT snapshot,snapshot_hash FROM recovery_receipts WHERE ticket=?',(ticket,)).fetchone()
    try:
        intact=bool(saved) and saved[1]==digest and _digest(json.loads(saved[0]))==digest
    except ValueError:
        intact=False
    if not intact:
        raise _Stop(_result('blocked','이전 값을 보관하지 못해 적용하지 않았습니다.',
                            blockers=[_block('backup-missing','이전 값을 보관하고 다시 읽어 확인하지 못했습니다.')]))
    for event,rt in pairs:
        changed=db.execute('DELETE FROM delivery WHERE event=? AND route=? AND accepted=0 AND attempts>=3',(event,rt)).rowcount
        if changed!=1:
            raise _Stop(_result('stale','검토한 뒤 대상 상태가 바뀌어 적용하지 않았습니다. 새 차이를 확인하세요.',plan=_public(current)))
        # Reaching another hold proves the preceding retry failed, even if nobody looked it up.
        db.execute("UPDATE recovery_targets SET state='failed' WHERE event=? AND route=? AND state='pending'",(event,rt))
        db.execute("INSERT INTO recovery_targets(ticket,event,route,state) VALUES(?,?,?,'pending')",(ticket,event,rt))
    ok,checks=_verify_applied(db,pairs,now)
    if not ok:
        raise _Stop(_result('rolled_back','검증에 실패해 변경 전 상태를 그대로 두었습니다. 같은 요청은 다시 쓰지 않습니다.',checks=checks),
                    ('rolled_back','검증 실패 · 변경 전 상태 유지',checks,len(pairs),route))
    after=_digest(_pairs_state(db,pairs))
    db.execute("UPDATE recovery_receipts SET state='applied',updated=?,after_json=?,after_revision=?,detail=? WHERE ticket=?",
               (now,json.dumps(checks,ensure_ascii=False),after,
                _detail(len(pairs),route,'적용 직후 검증을 통과했습니다. 전달이 접수되기 전에는 해결이 아닙니다.',checks),ticket))
    return _result('applied','복구를 적용했고 즉시 검증을 통과했습니다. 아직 해결이 아닙니다. 다음 수집에서 전달이 접수되는지 재조회하세요.',
                   receipt=_receipt(db,ticket),checks=checks)


def apply(db,r,now):
    ticket=_ident(r.get('ticket'))
    if db.in_transaction:
        db.commit()
    prior=_receipt(db,ticket)
    if prior:
        return _result('duplicate','이미 처리된 요청입니다. 다시 실행하지 않고 기존 영수증을 보여 줍니다.',receipt=prior)
    approval=r.get('approval')
    if not isinstance(approval,dict) or approval.get('confirmed') is not True:
        return _result('needs-approval','별도 승인이 필요합니다. 아무것도 바꾸지 않았습니다.')
    result,record=_transact(db,lambda:_apply_locked(db,r,ticket,approval,now))
    if record:
        result['receipt']=_record_closed(db,ticket,r,now,*record)
    return result


def _move(db,full,state,message,checks,now):
    info=_info(full)
    detail=_detail(_int(info.get('count')),str(info.get('route','')),message,checks)
    moved=dict(full,detail=detail)
    if state!=full['state']:
        try:
            db.execute('BEGIN IMMEDIATE')
            changed=db.execute('UPDATE recovery_receipts SET state=?,updated=?,detail=? WHERE ticket=? AND state=?',
                               (state,now,detail,full['ticket'],full['state'])).rowcount
            db.commit()
            moved=dict(full,state=state,updated=now,detail=detail) if changed else _full(db,full['ticket'])
        except sqlite3.Error:
            _quiet_rollback(db)
    return moved


def _targets(db,ticket):
    # The delivery rows disappear when the event is sent; the per-ticket evidence must survive.
    return db.execute('''SELECT t.event,t.route,t.state,d.attempts FROM recovery_targets t
        LEFT JOIN delivery d ON d.event=t.event AND d.route=t.route
        WHERE t.ticket=? ORDER BY t.route,t.event''',(ticket,)).fetchall()


def _evaluate(db,full,now):
    """Re-check an earlier receipt against the live store. Only a delivery acceptance resolves it."""
    if full['state'] not in ('applied','started'):
        return full
    try:
        snapshot=json.loads(full['snapshot'] or '[]')
    except ValueError:
        snapshot=[]
    pairs=[[s['event'],s['route']] for s in snapshot if isinstance(s,dict) and 'event' in s and 'route' in s]
    if not pairs:
        return dict(full,detail=_detail(0,'','보관본을 읽지 못해 확인할 수 없습니다. 재실행하지 않습니다.',[]))
    if full['state']=='started':
        if _digest(_pairs_state(db,pairs))==full['revision']:
            return _move(db,full,'not_applied','실행 전 상태 그대로입니다. 적용되지 않았음을 확인했습니다. 필요하면 새로 검토하세요.',[],now)
        return dict(full,detail=_detail(len(pairs),str(_info(full).get('route','')),
                                         '현재 상태가 실행 전과 달라 결과를 확정하지 못했습니다. 재실행하지 않습니다.',[]))
    targets=_targets(db,full['ticket'])
    if _digest(snapshot)!=full['snapshot_hash'] or pairs!=[[t[0],t[1]] for t in targets]:
        return dict(full,detail=_detail(len(pairs),str(_info(full).get('route','')),
                        '이 영수증의 경로별 접수 기록을 확인할 수 없어 해결로 표시하지 않습니다.',[]))
    accepted=failed=pending=closed=0
    by_route={}
    for event,route,state,attempts in targets:
        done,count=by_route.get(route,(0,0))
        by_route[route]=(done+(state=='accepted'),count+1)
        if state=='accepted':
            accepted+=1
        elif state=='failed' or (state=='pending' and attempts and attempts>=3):
            failed+=1
        elif state=='pending':
            pending+=1
        else:
            closed+=1
    last,stale=_worker(db,now)
    total=len(pairs)
    checks=[_check('전달 접수',accepted==total,f'접수 {accepted} · 대기 {pending} · 재실패 {failed} · 확인 처리 {closed} / {total}'),
            _check('수집기 확인',not stale,f'마지막 확인 {_clock(last)}')]
    if len(by_route)>1:
        checks.extend(_check(ROUTES.get(route,route)+' 접수',done==count,f'접수 {done} / {count}')
                      for route,(done,count) in by_route.items())
    if failed:
        state,message='failed','재시도했지만 전달이 다시 실패했습니다. 해결되지 않았습니다. 경로 설정과 대상 서버를 진단하세요.'
    elif pending:
        state,message='applied','전달 접수를 기다리는 중입니다. 아직 해결이 아닙니다.'
    elif closed:
        state,message='closed','사건이 변경되거나 확인 처리되어 전달 접수 여부를 검증하지 못했습니다. 해결로 표시하지 않습니다.'
    elif stale:
        state,message='applied','전달은 접수됐지만 수집기 확인이 오래되어 해결로 표시하지 않습니다.'
    else:
        state,message='resolved','전달 접수와 수집기 확인이 모두 확인되어 해결로 표시합니다.'
    return _move(db,full,state,message,checks,now)


def lookup(db,r,now):
    ticket=_ident(r.get('ticket'))
    if db.in_transaction:
        db.commit()
    full=_full(db,ticket)
    if not full:
        if r.get('fence') is not True:
            expires=_int(r.get('expiresAt'))
            if expires and now>expires:
                return _result('none','영수증이 없고 요청이 만료되어 실행되지 않았습니다. 필요하면 새로 검토하세요.')
            return _result('none','영수증이 아직 없습니다. 요청이 도착하지 않았거나 처리 중일 수 있습니다. 다시 실행하지 말고 차단 조회를 하세요.')
        _record_closed(db,ticket,r,now,'cancelled','결과 불명 요청 차단 · 이후 도착해도 실행하지 않습니다.')
        full=_full(db,ticket)
        if not full:
            return _result('unknown','차단 표식을 쓰지 못했습니다. 요청이 늦게 도착할 수 있으니 다시 조회하세요.')
        if full['state']=='cancelled':
            return _result('fenced','결과를 확인할 수 없던 요청을 차단했습니다. 이 요청은 실행되지 않으며 다시 쓰지 않습니다.',receipt=_shape(full))
    full=_evaluate(db,full,now)
    shaped=_shape(full)
    return _result(full['state'],shaped['message'] or shaped['stateText'],receipt=shaped)


def rollback(db,r,now):
    ticket=_ident(r.get('ticket'))
    approval=r.get('approval')
    if not isinstance(approval,dict) or approval.get('confirmed') is not True:
        return _result('needs-approval','원복도 별도 승인이 필요합니다. 아무것도 바꾸지 않았습니다.')

    def work():
        full=_full(db,ticket)
        if not full:
            raise _Stop(_result('none','영수증이 없어 원복할 대상이 없습니다.'))
        receipt=_shape(full)
        if approval.get('scope')!=full['scope_hash']:
            raise _Stop(_result('needs-approval','승인 범위가 영수증과 다릅니다. 원복하지 않았습니다.',receipt=receipt))
        if full['state']!='applied':
            raise _Stop(_result('not-rollbackable',f'현재 상태({receipt["stateText"]})에서는 원복할 수 없습니다.',receipt=receipt))
        try:
            snapshot=json.loads(full['snapshot'] or '[]')
        except ValueError:
            snapshot=None
        if not isinstance(snapshot,list) or not snapshot or _digest(snapshot)!=full['snapshot_hash']:
            raise _Stop(_result('blocked','보관한 이전 값을 확인할 수 없어 원복하지 않았습니다.',receipt=receipt,
                                blockers=[_block('backup-missing','보관본이 없거나 달라졌습니다.')]))
        pairs=[[s['event'],s['route']] for s in snapshot]
        targets=_targets(db,ticket)
        if (pairs!=[[t[0],t[1]] for t in targets if t[2]=='pending']
                or _digest(_pairs_state(db,pairs))!=full['after_revision']):
            raise _Stop(_result('stale','이미 재시도가 시작되었거나 사건이 바뀌어 원복하지 않았습니다.',receipt=receipt))
        for s in snapshot:
            db.execute('INSERT INTO delivery VALUES(?,?,?,?,?)',(s['event'],s['route'],s['attempts'],s['due'],s['accepted']))
        if _digest(_pairs_state(db,pairs))!=full['revision']:
            raise _Stop(_result('failed','원복 검증에 실패해 변경하지 않았습니다.',receipt=receipt))
        db.execute("UPDATE recovery_targets SET state='rolled_back' WHERE ticket=?",(ticket,))
        checks=[_check('이전 값 복원',True,f'전달 보류 {len(pairs)}건을 실행 전 값으로 복원')]
        info=_info(full)
        db.execute("UPDATE recovery_receipts SET state='rolled_back',updated=?,detail=? WHERE ticket=? AND state='applied'",
                   (now,_detail(_int(info.get('count')),str(info.get('route','')),'보관한 이전 값으로 원복했습니다.',checks),ticket))
        return _result('rolled_back','보관한 이전 값으로 원복했습니다. 보류 상태가 실행 전과 같습니다.',receipt=_receipt(db,ticket),checks=checks)

    result,_ignored=_transact(db,work)
    return result


def export(db,now):
    """Redacted JSON for the user to save. Counters, times and fixed labels only; no paths, no log text."""
    body=dict(format='maru-incident-report/1',exportedAt=now,exportedText=_clock(now),report=report(db,now))
    return dict(status='ok',message='경로와 로그 원문은 포함하지 않았습니다.',
                filename='incident-'+time.strftime('%Y%m%d-%H%M%S',time.localtime(now))+'.json',
                text=json.dumps(body,ensure_ascii=False,indent=2,sort_keys=True))


def dispatch(db,action,r):
    if not isinstance(r,dict):
        raise ValueError('입력 형식을 확인하세요.')
    now=int(time.time())
    if action=='incident-report':
        return report(db,now)
    if action=='recovery-plan':
        return _public(assess(db,r,now))
    if action=='recovery-apply':
        return apply(db,r,now)
    if action=='recovery-lookup':
        return lookup(db,r,now)
    if action=='recovery-rollback':
        return rollback(db,r,now)
    if action=='recovery-export':
        return export(db,now)
    raise ValueError('지원하지 않는 동작')
