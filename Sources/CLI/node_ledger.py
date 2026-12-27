"""One owner, one local measurement at a time. Never executes service commands."""
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import time
import uuid

import node_gates
import node_inventory
import service_snapshot

PROTOCOL = 1
PROBE = Path(__file__).resolve().parent.parent / 'Helpers' / 'MaruNodeProbe'
PILOTS = {'home': 'S48', 'brain': 'I13'}
ACTIVE = ('accepted', 'running', 'checking', 'unknown')
LABELS = {'accepted':'접수', 'running':'실행 중', 'checking':'결과 대조', 'unknown':'결과 미확인',
          'completed':'기록 완료', 'failed':'점검 실패', 'aborted':'기록 없음 · 중단', 'revoked':'권한 철회'}


def schema(db):
    db.execute('PRAGMA fullfsync=ON')
    db.executescript('''
        CREATE TABLE IF NOT EXISTS node_version(version INTEGER PRIMARY KEY);
        INSERT INTO node_version SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM node_version);
    ''')
    if db.execute('SELECT version FROM node_version').fetchall() != [(PROTOCOL,)]:
        raise ValueError('지원하지 않는 노드 원장입니다. 호환되는 앱에서 확인하세요.')
    db.executescript('''
        CREATE TABLE IF NOT EXISTS node_authority(
            role TEXT PRIMARY KEY, node TEXT NOT NULL, generation INTEGER NOT NULL,
            revision TEXT NOT NULL, boot TEXT NOT NULL, issued INTEGER NOT NULL, expiry INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS node_plans(
            id TEXT PRIMARY KEY, digest TEXT NOT NULL, contract TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS node_operations(
            id TEXT PRIMARY KEY, role TEXT NOT NULL, service TEXT NOT NULL, state TEXT NOT NULL,
            updated INTEGER NOT NULL, report TEXT);
        CREATE UNIQUE INDEX IF NOT EXISTS one_node_writer ON node_operations((1))
            WHERE state IN ('accepted','running','checking','unknown');
        CREATE TABLE IF NOT EXISTS node_audit(
            stamp INTEGER NOT NULL, role TEXT NOT NULL, reference TEXT NOT NULL, event TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS node_restores(
            backupID TEXT PRIMARY KEY, verifiedAt INTEGER NOT NULL, rehearsal INTEGER NOT NULL);
    ''')


@contextmanager
def transaction(db):
    with db:
        db.execute('BEGIN IMMEDIATE')
        yield


@contextmanager
def writer(db):
    # Process death releases this lock. Absence of a heartbeat alone does not prove death.
    path = db.execute('PRAGMA database_list').fetchone()[2]
    if not path:
        raise ValueError('실행에는 기기 원장이 필요합니다.')
    fd = os.open(path+'.node.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError('노드 실행 잠금 권한을 확인하세요.')
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def boot():
    value = service_snapshot.boot_session()
    if not value:
        raise ValueError('부팅 세션을 확인할 수 없습니다.')
    return str(uuid.UUID(value.strip())).upper()


def now():
    return int(time.time())


def ticks():
    # Plan and approval run in different system Python 3.9 processes on macOS.
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC) // 1_000_000_000


def _audit(db, role, ref, event):
    db.execute('INSERT INTO node_audit VALUES(?,?,?,?)', (now(),role,ref,event))


def _current(inv):
    if not inv['fresh'] or not inv['nodeID'] or not inv['revision'] or inv['nodeID'] != service_snapshot.identity():
        raise ValueError('이 Mac의 최근 조사가 필요합니다. 대상과 관측 시각을 확인하세요.')


def authority(db, role, inv):
    row = db.execute('SELECT node,generation,revision,boot,issued,expiry FROM node_authority WHERE role=?',(role,)).fetchone()
    if not row:
        return dict(generation=0, enabled=False, expiry=0)
    node, gen, revision, session, issued, expiry = row
    enabled = bool(expiry and issued <= now() < expiry and inv['fresh'] and node == inv['nodeID']
                   and revision == inv['revision'] and node == service_snapshot.identity() and session == boot())
    return dict(generation=gen, enabled=enabled, expiry=expiry)


def permission(db, role, r, inv, enable):
    if r.get('confirmed') is not True:
        raise ValueError('점검 권한 변경을 먼저 확인하세요.')
    with transaction(db):
        old = db.execute('SELECT generation FROM node_authority WHERE role=?',(role,)).fetchone()
        gen = (old[0] if old else 0) + 1
        if gen >= 2**63:
            raise ValueError('실행권 세대가 소진됐습니다. 현장 확인이 필요합니다.')
        if enable:
            _current(inv)
            if (r.get('nodeID'),r.get('revision'),r.get('generation')) != (inv['nodeID'],inv['revision'],gen-1):
                raise ValueError('기기·등록 정보·권한이 바뀌었습니다. 다시 확인하세요.')
            if active(db):
                raise ValueError('미종결 요청을 먼저 대조하세요.')
        stamp = now()
        db.execute('INSERT OR REPLACE INTO node_authority VALUES(?,?,?,?,?,?,?)',
                   (role,inv['nodeID'] if enable else '',gen,inv['revision'] if enable else '',
                    boot() if enable else '',stamp,stamp+28800 if enable else 0))
        _audit(db,role,str(gen),'grant' if enable else 'revoke')


def active(db):
    return db.execute("SELECT id FROM node_operations WHERE state IN ('accepted','running','checking','unknown')").fetchone()


def _execution_revision():
    # A plan is valid for the reviewed runner and helper, not for the next app update.
    digest = hashlib.sha256(Path(__file__).read_bytes())
    if PROBE.is_file():
        with PROBE.open('rb') as stream:
            for block in iter(lambda:stream.read(131072), b''):
                digest.update(block)
    return digest.hexdigest()


def _digest(contract):
    return hashlib.sha256(json.dumps(contract,sort_keys=True,separators=(',',':')).encode()).hexdigest()


def _require_scope(db, role, service, inv):
    _current(inv)
    auth = authority(db,role,inv)
    if not auth['enabled']:
        raise ValueError('이 Mac의 점검 권한이 없거나 만료되었습니다. 대상을 다시 확인하세요.')
    if service != 'health':
        if (service != PILOTS[role] or not any(row['id']==service and not row['warning'] for row in inv['rows'])
                or not node_gates.pilot_ready(db,role,service,inv['nodeID'],inv['revision'])):
            raise ValueError('시범 대상의 관측과 단일 실행 승인 근거를 확인하세요.')
    return auth['generation']


def plan(db, role, service, inventory):
    with transaction(db):
        if active(db):
            raise ValueError('이전 점검이 끝나지 않았습니다. 영수증을 대조하세요.')
        inv = inventory()
        gen = _require_scope(db,role,service,inv)
        stamp = now()
        contract = dict(protocolVersion=PROTOCOL, role=role, serviceID=service, nodeID=inv['nodeID'],
                        operationID=str(uuid.uuid4()), action='sample', generation=gen,
                        approval=0 if service=='health' else node_gates.pilot_approval(db,role,service),
                        runner=_execution_revision(),
                        expectedRevision=inv['revision'], observed=inv['observed'], boot=boot(),
                        owner=os.getuid(), issuedAt=stamp, ticks=ticks(), expiresAt=stamp+300)
        digest = _digest(contract)
        db.execute('INSERT INTO node_plans VALUES(?,?,?)',(contract['operationID'],digest,json.dumps(contract)))
        return dict(contract,planDigest=digest)


def _validate(db, c, inventory):
    inv = inventory()
    elapsed = now()-c['issuedAt']
    running = ticks()-c['ticks']
    if (c['protocolVersion'] != PROTOCOL or c['owner'] != os.getuid() or c['action'] != 'sample'
            or c['runner'] != _execution_revision()
            or (inv['nodeID'],inv['revision'],inv['observed']) != (c['nodeID'],c['expectedRevision'],c['observed'])
            or c['boot'] != boot() or not 0 <= elapsed < 300 or not 0 <= running < 300 or abs(running-elapsed)>2
            or (c['serviceID']!='health' and c['approval']!=node_gates.pilot_approval(db,c['role'],c['serviceID']))
            or now() >= c['expiresAt'] or c['generation'] != _require_scope(db,c['role'],c['serviceID'],inv)):
        raise ValueError('승인 기한·기기·세대 또는 관측이 바뀌었습니다. 새 계획을 확인하세요.')


def _state(db, op, state, report=None):
    db.execute('UPDATE node_operations SET state=?,updated=?,report=? WHERE id=?',
               (state,now(),json.dumps(report) if report is not None else None,op))
    role, service = db.execute('SELECT role,service FROM node_operations WHERE id=?',(op,)).fetchone()
    if state not in ACTIVE and service != 'health':
        node_gates.finish_pilot(db,role,service,op,state=='completed')
    _audit(db,role,op,state)


def receipt(db, op):
    row = db.execute('''SELECT role,service,state,updated,report,digest,contract FROM node_operations
                        JOIN node_plans USING(id) WHERE id=?''',(op,)).fetchone()
    if not row:
        return None
    role,service,state,stamp,report,digest,contract = row
    data = json.loads(contract)
    return dict(id=op, role=role, serviceID=service, state=state, label=LABELS[state], updated=stamp,
                pending=state in ACTIVE, generation=data['generation'], nodeID=data['nodeID'],
                planDigest=digest, report=json.loads(report) if report else None)


def history(db, role):
    return [receipt(db,op) for op, in db.execute('''SELECT id FROM node_operations WHERE role=?
        ORDER BY state IN ('accepted','running','checking','unknown') DESC,rowid DESC LIMIT 20''',(role,))]


def sample():
    result = subprocess.run([PROBE,'--sample'],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL,timeout=10,check=True)
    report = json.loads(result.stdout)
    if not service_snapshot.valid_report(report) or not 0 <= now()-report['observed'] < 30 or report['boot'] != boot():
        raise ValueError('현재 부팅 세션에서 생성한 측정값이 아닙니다.')
    return {k:report[k] for k in ('observed','freeBytes','uptime','load','pressure','status')}


def _live_revision(role):
    data = service_snapshot.snapshot(registrations_only=True)
    return node_inventory.inventory(role,data)['revision']


def apply(db, role, r, inventory):
    if r.get('confirmed') is not True or not isinstance(r.get('plan'),dict):
        raise ValueError('이 계획을 한 번 실행하도록 승인하세요.')
    contract = r['plan'].copy()
    digest = contract.pop('planDigest',None)
    op = contract.get('operationID')
    if not isinstance(op,str):
        raise ValueError('요청 번호를 확인하세요.')
    with transaction(db):
        saved = db.execute('SELECT digest FROM node_plans WHERE id=?',(op,)).fetchone()
        if not saved or saved[0] != digest or _digest(contract) != digest or contract['role'] != role:
            _audit(db,role,op if saved else '', 'conflict')
            conflict = True
        else:
            conflict = False
    if conflict:
        raise ValueError('저장된 요청과 다른 내용입니다. 원래 영수증을 확인하세요.')
    previous = receipt(db,op)
    if previous:
        return previous
    try:
        with writer(db):
            with transaction(db):
                previous = receipt(db,op)
                if previous:
                    return previous
                if active(db):
                    raise ValueError('이전 요청의 처리 여부를 먼저 대조하세요.')
                _validate(db,contract,inventory)
                service = contract['serviceID']
                if service != 'health':
                    node_gates.record_pilot(db,role,service,op)
                db.execute("INSERT INTO node_operations VALUES(?,?,?,'accepted',?,NULL)",(op,role,service,now()))
                _audit(db,role,op,'accepted')
            try:
                revision = _live_revision(role)
                with transaction(db):
                    inv = inventory()
                    auth = authority(db,role,inv)
                    if (not auth['enabled'] or auth['generation'] != contract['generation']
                            or (service != 'health' and not node_gates.pilot_active(db,role,service,op))):
                        _state(db,op,'revoked')
                        return receipt(db,op)
                    if (revision != contract['expectedRevision'] or inv['observed'] != contract['observed']
                            or now() >= contract['expiresAt']):
                        _state(db,op,'aborted')
                        return receipt(db,op)
                    _state(db,op,'running')
                report = sample()
                with transaction(db):
                    _state(db,op,'checking')
                with transaction(db):
                    # No effects outside this DB: the sole publication and final state commit together.
                    inv = inventory()
                    auth = authority(db,role,inv)
                    if (not auth['enabled'] or auth['generation'] != contract['generation']
                            or (service != 'health' and not node_gates.pilot_active(db,role,service,op))):
                        _state(db,op,'revoked')
                    elif now() >= contract['expiresAt'] or inv['observed'] != contract['observed']:
                        _state(db,op,'aborted')
                    else:
                        _state(db,op,'completed',report)
            except (ValueError, OSError, subprocess.SubprocessError):
                with transaction(db):
                    _state(db,op,'failed')
            return receipt(db,op)
    except BlockingIOError:
        previous = receipt(db,op)
        if previous:
            return previous
        raise ValueError('다른 점검이 진행 중입니다. 다시 실행하지 말고 영수증을 확인하세요.')


def reconcile(db, role, op):
    current = receipt(db,op)
    if not current or current['role'] != role:
        raise ValueError('이 역할의 점검 영수증이 없습니다.')
    if current['pending']:
        try:
            with writer(db), transaction(db):
                current = receipt(db,op)
                if current['pending']:
                    if current['nodeID'] != service_snapshot.identity() or current['report'] is not None:
                        _state(db,op,'unknown')
                    else:
                        # The runner no longer holds the file lock, and no local publication committed.
                        _state(db,op,'aborted')
                current = receipt(db,op)
        except BlockingIOError:
            return receipt(db,op)
    return current
