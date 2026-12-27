"""One durable approval slot, a detached owner and bounded unittest evidence."""
from contextlib import closing, contextmanager, suppress
from datetime import datetime, timezone
import fcntl
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import stat
import subprocess
import sys
import threading
import time
import uuid

if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from sheet_common import BASE, SheetError, ticks, valid_id
import sheet_inspect


_ADAPTER = 'python.unittest/1'
_LIMIT = 300
_RETENTION = 30 * 86400 * 1000
_PROOF_LIMIT = 4096
_COUNTS = ('passed', 'failed', 'skipped')
_IDS = ('runId', 'planId', 'projectId', 'moduleId')
_SCHEMA = (
    '''CREATE TABLE runs (
        runId TEXT PRIMARY KEY NOT NULL, planId TEXT UNIQUE NOT NULL,
        projectId TEXT NOT NULL, moduleId TEXT NOT NULL, targetRevision TEXT NOT NULL,
        planDigest TEXT NOT NULL, consumedAt INTEGER NOT NULL, adapter TEXT NOT NULL,
        version INTEGER NOT NULL DEFAULT 1, phase TEXT NOT NULL, outcome TEXT, reasonCode TEXT,
        startedAt INTEGER, finishedAt INTEGER, stopRequestedAt INTEGER, stopCause TEXT,
        terminationConfirmed INTEGER NOT NULL DEFAULT 0, exitCode INTEGER,
        passed INTEGER, failed INTEGER, skipped INTEGER, scopeComplete INTEGER NOT NULL DEFAULT 0,
        boot TEXT, pgid INTEGER,
        CHECK (phase IN ('reserved','starting','running','stopping','unresolved','finished')),
        CHECK (terminationConfirmed = (phase = 'finished') AND terminationConfirmed = (finishedAt IS NOT NULL)),
        CHECK (terminationConfirmed = (boot IS NULL) AND (pgid IS NULL OR pgid > 1)),
        CHECK (exitCode BETWEEN 0 AND 255 AND scopeComplete IN (0,1)),
        CHECK ((passed IS NULL) = (failed IS NULL) AND (failed IS NULL) = (skipped IS NULL))
    )''',
    'CREATE UNIQUE INDEX one_active ON runs(terminationConfirmed) WHERE terminationConfirmed = 0',
    'CREATE INDEX by_target ON runs(projectId,moduleId,consumedAt DESC)',
    'CREATE INDEX expiry ON runs(finishedAt) WHERE finishedAt IS NOT NULL',
)


def _ms():
    return time.time_ns() // 1_000_000


def _iso(value):
    if value is not None:
        return datetime.fromtimestamp(value / 1000, timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z')


def _env():
    return {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(Path.home()), 'LC_ALL': 'C'}


@lru_cache(maxsize=1)
def _boot():
    try:
        if sys.platform == 'darwin':
            value = subprocess.check_output(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'],
                                            stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                            env=_env(), timeout=2, text=True)
        else:
            value = Path('/proc/sys/kernel/random/boot_id').read_text('ascii')
        return str(uuid.UUID(value.strip()))
    except (OSError, subprocess.SubprocessError, ValueError):
        raise SheetError('STORE_UNAVAILABLE') from None


def _root():
    return Path.home() / 'Library/Application Support/MARU WorkBench/sheet'


def _private(info):
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or stat.S_IMODE(info.st_mode) != 0o600):
        raise SheetError('STORE_UNAVAILABLE')


def _file(path, create=False):
    flags = os.O_NOFOLLOW | os.O_NONBLOCK | os.O_RDWR
    fd = os.open(path, flags | os.O_CREAT if create else flags, 0o600)
    stream = os.fdopen(fd, 'r+b', buffering=0)
    try:
        _private(os.fstat(fd))
        return stream
    except SheetError:
        stream.close()
        raise


def _lock(stream):
    try:
        fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except BlockingIOError:
        return False


def _directory():
    home = Path.home()
    if not home.is_absolute() or home.resolve() != home:
        raise SheetError('STORE_UNAVAILABLE')
    path = home
    for part in _root().relative_to(home).parts:
        path /= part
        path.mkdir(mode=0o700, exist_ok=True)
        info = path.lstat()
        if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o022 or (path == _root() and stat.S_IMODE(info.st_mode) != 0o700)):
            raise SheetError('STORE_UNAVAILABLE')
    return path


def _connect():
    root = _directory()
    path = root / 'runs.sqlite3'
    # Serialize first creation. A missing or truncated *existing* ledger must not
    # become an empty store, even when the previous owner is no longer alive.
    with _file(root / 'ledger.lock', create=True) as guard:
        deadline = ticks() + 0.5
        while not _lock(guard):
            if ticks() >= deadline:
                raise SheetError('STORE_BUSY')
            time.sleep(0.01)
        for ext in ('-journal', '-wal', '-shm'):
            with suppress(FileNotFoundError):
                _private(Path(str(path) + ext).lstat())
        marker = guard.read(2)
        try:
            info = path.lstat()
        except FileNotFoundError:
            if marker:
                raise SheetError('STORE_CORRUPT')
            os.close(os.open(path, os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o600))
            with _file(root / 'supervisor.lock', create=True), closing(sqlite3.connect(path)) as db, db:
                db.execute('BEGIN IMMEDIATE')
                for statement in _SCHEMA:
                    db.execute(statement)
                db.execute('PRAGMA user_version = 1')
            guard.write(b'1')
            os.fsync(guard)
        else:
            _private(info)
            if not info.st_size or marker != b'1':
                raise SheetError('STORE_CORRUPT')
            _private((root / 'supervisor.lock').lstat())
        return sqlite3.connect(path.as_uri() + '?mode=rw', uri=True, timeout=0.4, isolation_level=None)


@contextmanager
def _ledger():
    try:
        with closing(_connect()) as db:
            db.row_factory = sqlite3.Row
            db.execute('PRAGMA trusted_schema = OFF')
            db.execute('PRAGMA secure_delete = ON')
            db.execute('PRAGMA foreign_keys = ON')
            if db.execute('PRAGMA user_version').fetchone()[0] != 1:
                raise SheetError('SCHEMA_INCOMPATIBLE')
            if {r[0] for r in db.execute('SELECT sql FROM sqlite_master WHERE sql IS NOT NULL')} != set(_SCHEMA):
                raise SheetError('STORE_CORRUPT')
            cutoff = _ms() - _RETENTION
            expired = 'FROM runs WHERE finishedAt <= ? AND terminationConfirmed = 1'
            if db.execute('SELECT 1 ' + expired + ' LIMIT 1', (cutoff,)).fetchone():
                with _transaction(db):
                    for row in db.execute('SELECT * ' + expired, (cutoff,)):
                        _view(row)
                    db.execute('DELETE ' + expired, (cutoff,))
            yield db
    except sqlite3.Error as exc:
        if 'locked' in str(exc) or 'busy' in str(exc):
            raise SheetError('STORE_BUSY') from None
        if isinstance(exc, sqlite3.OperationalError):
            raise SheetError('STORE_UNAVAILABLE') from None
        raise SheetError('STORE_CORRUPT') from None
    except OSError:
        raise SheetError('STORE_UNAVAILABLE') from None


@contextmanager
def _transaction(db):
    db.execute('BEGIN IMMEDIATE')
    try:
        yield
        try:
            db.commit()
        except sqlite3.Error:
            raise SheetError('COMMIT_UNCERTAIN') from None
    finally:
        if db.in_transaction:
            db.rollback()


def _change(db, row, **updates):
    sets = ', '.join(key + '=?' for key in updates)
    changed = db.execute('UPDATE runs SET version=version+1, ' + sets +
                         ' WHERE runId=? AND version=? AND phase=? AND terminationConfirmed=0',
                         (*updates.values(), row['runId'], row['version'], row['phase']))
    if changed.rowcount != 1:
        raise SheetError('STORE_CORRUPT')
    return {**row, **updates, 'version': row['version'] + 1}


def _finish(db, row, reason, outcome=None, *, lease=None, **evidence):
    result = _change(db, row, phase='finished', terminationConfirmed=1, finishedAt=_ms(),
                     boot=None, pgid=None, reasonCode=reason, outcome=outcome, **evidence)
    # Release while the write transaction still excludes the next reservation.
    if lease is not None:
        fcntl.flock(lease, fcntl.LOCK_UN)
    return result


def _result(code, counts, complete, conflict=False):
    if counts and counts['failed']:
        return 'failed', 'TEST_FAILED'
    if code not in (0, 5, None):
        return 'failed', 'NONZERO_EXIT'
    if code is None:
        return 'unknown', 'EXIT_UNKNOWN'
    if counts is None:
        return 'unknown', 'EVIDENCE_CONFLICT' if conflict else 'FINAL_MISSING'
    if not complete:
        return 'unknown', 'SCOPE_INCOMPLETE'
    if not counts['passed']:
        return 'unverified', 'ALL_SKIPPED' if counts['skipped'] else 'NO_TESTS'
    if code == 5:
        return 'unknown', 'EVIDENCE_CONFLICT'
    return 'passed', None


def _count(n):
    return type(n) is int and 0 <= n <= 2147483647


def _view(row):
    # Only project validated public fields. Never surface arbitrary store text.
    counts = None if row['passed'] is None else {k: row[k] for k in _COUNTS}
    phase, reason, outcome = row['phase'], row['reasonCode'], row['outcome']
    code, complete = row['exitCode'], row['scopeComplete']
    started, finished = row['startedAt'], row['finishedAt']
    valid = (all(valid_id(row[k]) for k in _IDS) and row['adapter'] == _ADAPTER
             and re.fullmatch('sha256:[0-9a-f]{64}', str(row['targetRevision']))
             and all(t is None or type(t) is int and 0 <= t < 253402300800000 for t in (started, finished))
             and (code is None or type(code) is int and 0 <= code <= 255)
             and complete in (0, 1) and (not complete or counts)
             and (not counts or all(map(_count, counts.values())) and _count(sum(counts.values())))
             and (phase == 'finished') == (finished is not None) == bool(row['terminationConfirmed']))
    if not valid:
        raise SheetError('STORE_CORRUPT')
    if phase == 'finished':
        if outcome is None:
            valid = (started is None and counts is None and code is None and reason in
                     ('CANCELLED_BEFORE_START', 'RESERVATION_REVOKED', 'TARGET_CHANGED',
                      'APPROVAL_EXPIRED', 'ACCESS_DENIED', 'SPAWN_FAILED'))
        elif outcome in ('stopped', 'timedOut'):
            valid = started is not None and reason == ('USER_STOPPED' if outcome == 'stopped' else 'DEADLINE_STOPPED')
        elif outcome == 'failed' and reason == 'NONZERO_EXIT' and code is None:
            valid = started is not None  # signal termination
        else:
            valid = ((started is not None or reason == 'EXIT_UNKNOWN')
                     and (outcome, reason) == _result(code, counts, complete, reason == 'EVIDENCE_CONFLICT'))
    else:
        valid = (counts is None and code is None and
                 ((phase == 'unresolved' and outcome == 'unknown' and reason in ('START_UNCERTAIN', 'TERMINATION_UNCERTAIN'))
                  or (phase == 'stopping' and outcome is None and reason in ('CANCEL_REQUESTED', 'DEADLINE_REACHED'))
                  or (phase in ('reserved', 'starting', 'running') and reason is outcome is None
                      and (phase == 'running') == (started is not None))))
    if not valid:
        raise SheetError('STORE_CORRUPT')
    return dict({k: row[k] for k in _IDS}, targetRevision=row['targetRevision'], phase=phase,
                outcome=outcome, reasonCode=reason, startedAt=_iso(started), finishedAt=_iso(finished),
                terminationConfirmed=finished is not None, exitCode=code, counts=counts, scopeComplete=bool(complete))


def _find(db, run_id):
    if run_id is None:
        return db.execute('SELECT * FROM runs WHERE terminationConfirmed=0').fetchone()
    return db.execute('SELECT * FROM runs WHERE runId=?', (run_id,)).fetchone()


def _reconcile(db, row):
    if row['terminationConfirmed']:
        return row
    _view(row)
    # The exact same open-file lock crosses exec; neither PID reuse nor CLI
    # disconnection can transfer ownership. No observer ever sends a signal.
    with _file(_root() / 'supervisor.lock') as lease:
        if not _lock(lease):
            return row
        if row['phase'] == 'reserved':
            return _finish(db, row, 'RESERVATION_REVOKED')
        try:
            boot = str(uuid.UUID(row['boot']))
        except (TypeError, ValueError, AttributeError):
            raise SheetError('STORE_CORRUPT') from None
        if boot != _boot():
            return _finish(db, row, 'EXIT_UNKNOWN', 'unknown')
        group = row['pgid']
        if group is not None:
            if type(group) is not int or not 1 < group <= 2147483647 or row['startedAt'] is None:
                raise SheetError('STORE_CORRUPT')
            try:
                os.killpg(group, 0)
            except ProcessLookupError:
                return _finish(db, row, 'EXIT_UNKNOWN', 'unknown')
            except PermissionError:
                pass
        if row['phase'] == 'unresolved':
            return row
        reason = 'TERMINATION_UNCERTAIN' if group else 'START_UNCERTAIN'
        return _change(db, row, phase='unresolved', reasonCode=reason, outcome='unknown')


def _stop(db, row, cause):
    if row['phase'] == 'reserved':
        return _finish(db, row, 'CANCELLED_BEFORE_START')
    if row['phase'] not in ('starting', 'running'):
        return row
    return _change(db, row, phase='stopping', stopCause=cause, reasonCode=cause, stopRequestedAt=_ms())


def status(run_id=None):
    with _ledger() as db, _transaction(db):
        row = _find(db, run_id)
        if row is None:
            if run_id is not None:
                raise SheetError('RUN_NOT_FOUND')
            return None
        row = _reconcile(db, row)
        return None if run_id is None and row['terminationConfirmed'] else _view(row)


def cancel(run_id):
    if not valid_id(run_id):
        raise SheetError('BAD_REQUEST')
    with _ledger() as db, _transaction(db):
        row = _find(db, run_id)
        if row is None:
            raise SheetError('RUN_NOT_FOUND')
        return _view(_stop(db, _reconcile(db, row), 'CANCEL_REQUESTED'))


def latest(project_id, module_id):
    with _ledger() as db:
        row = db.execute('SELECT * FROM runs WHERE projectId=? AND moduleId=? ORDER BY consumedAt DESC, rowid DESC LIMIT 1',
                         (project_id, module_id)).fetchone()
        return _view(row)['runId'] if row else None


def _digest(job):
    return hashlib.sha256(json.dumps(job, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def _reserve(db, job, lease):
    run_id, plan = job['runId'], job['plan']
    digest = _digest(job)
    boot = _boot()
    with _transaction(db):
        row = _find(db, run_id)
        if row:
            if row['planDigest'] != digest:
                raise SheetError('RUN_ID_CONFLICT', run_id)
            return _view(_reconcile(db, row)), False
        consumed = db.execute('SELECT runId FROM runs WHERE planId=?', (plan['planId'],)).fetchone()
        if consumed:
            raise SheetError('PLAN_CONSUMED', consumed[0])
        active = _find(db, None)
        if active:
            active = _reconcile(db, active)
            if not active['terminationConfirmed']:
                raise SheetError('RUN_BUSY', active['runId'])
        if not _lock(lease):
            raise SheetError('STORE_BUSY')
        if not 0 < job['expires'] - ticks() <= _LIMIT:
            raise SheetError('APPROVAL_EXPIRED')
        db.execute('''INSERT INTO runs (runId,planId,projectId,moduleId,targetRevision,
                      planDigest,consumedAt,adapter,phase,boot) VALUES (?,?,?,?,?,?,?,?,?,?)''',
                   (run_id, plan['planId'], job['projectId'], job['moduleId'], plan['targetRevision'],
                    digest, _ms(), plan['adapter'], 'reserved', boot))
        return _view(_find(db, run_id)), True


def submit(job):
    with _ledger() as db, _file(_root() / 'supervisor.lock') as lease:
        view, created = _reserve(db, job, lease)
        if not created:
            return view
        try:
            worker = subprocess.Popen([str(Path(sys.executable).resolve()), '-I', '-S', '-B', '-X',
                                       'pycache_prefix=/dev/null', str(BASE / 'sheet_runs.py')],
                                      cwd='/', env=_env(), start_new_session=True, stdin=subprocess.PIPE,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, pass_fds=(lease.fileno(),))
            threading.Thread(target=worker.wait, daemon=True).start()
            with worker.stdin:
                worker.stdin.write(json.dumps([lease.fileno(), job]).encode() + b'\n')
        except OSError:
            # Revoke only when the worker hasn't already claimed the reservation.
            with _transaction(db):
                row = _find(db, job['runId'])
                if row['phase'] == 'reserved':
                    row = _finish(db, row, 'SPAWN_FAILED')
                return _view(row)
        return view


def _recheck(job):
    plan = job['plan']
    target = job['projectPath'], job['modulePath']
    try:
        current = sheet_inspect.prepare(*target, plan['selectionId'])
        spec = sheet_inspect.command(*target)
    except (SheetError, OSError) as exc:
        return 'ACCESS_DENIED' if isinstance(exc, PermissionError) or getattr(exc, 'code', '') == 'ACCESS_DENIED' else 'TARGET_CHANGED'
    if any(c['reasonCode'] == 'ACCESS_DENIED' for c in current['checks']):
        return 'ACCESS_DENIED'
    if (current['readiness'] != 'ready' or current['projectId'] != job['projectId']
            or current['moduleId'] != job['moduleId'] or current['targetRevision'] != plan['targetRevision']
            or plan['adapter'] != _ADAPTER or plan['timeoutSeconds'] != _LIMIT or plan['approvalTtlSeconds'] != _LIMIT
            or plan['evidence'] != [c['key'] for c in current['checks']]
            or plan['effects'] != ['runsProjectCode', 'mayWriteFiles', 'mayUseNetwork']
            or any(plan[key] != value for key, value in spec.items())):
        return 'TARGET_CHANGED'
    return None


def _unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def _proof(raw, run_id):
    if len(raw) > _PROOF_LIMIT or not raw.endswith(b'\n') or raw.count(b'\n') != 1:
        return None, False
    try:
        obj = json.loads(raw.decode('utf-8'), object_pairs_hook=_unique)
    except (ValueError, RecursionError):
        return None, False
    if (not isinstance(obj, dict) or obj.keys() != {'v', 'kind', 'adapter', 'runId', 'scopeComplete', 'total', 'counts'}
            or type(obj['v']) is not int or obj['v'] != 1 or obj['kind'] != 'final' or obj['adapter'] != _ADAPTER
            or obj['runId'] != run_id or type(obj['scopeComplete']) is not bool or not _count(obj['total'])):
        return None, False
    counts = obj['counts']
    if (not isinstance(counts, dict) or counts.keys() != set(_COUNTS) or not all(map(_count, counts.values()))
            or sum(counts.values()) != obj['total']):
        return None, False
    return counts, obj['scopeComplete']


def _darwin_group_live(pgid):
    # /bin/ps is setuid and may not even launch under a macOS sandbox.
    # Query only the owned process group. Keep the zombie leader unreaped.
    import ctypes
    import errno
    proc = ctypes.CDLL('/usr/lib/libproc.dylib', use_errno=True)
    capacity = 16
    while True:
        members = (ctypes.c_int * capacity)()
        ctypes.set_errno(0)
        count = proc.proc_listpgrppids(pgid, members, ctypes.sizeof(members))
        if count < 0 or (count == 0 and ctypes.get_errno() not in (0, errno.ESRCH)):
            raise OSError(ctypes.get_errno(), 'proc_listpgrppids')
        if count < capacity:
            break
        capacity *= 2

    # sys/proc_info.h: PROC_PIDT_SHORTBSDINFO, struct proc_bsdshortinfo.
    info = (ctypes.c_uint32 * 16)()
    leader = others = False
    for index in range(count):
        pid = members[index]
        size = proc.proc_pidinfo(pid, 13, ctypes.c_uint64(0), info, ctypes.sizeof(info))
        if size == 0 and ctypes.get_errno() == errno.ESRCH:
            continue  # Exited between the two calls, including zombies.
        if size != ctypes.sizeof(info):
            raise OSError(ctypes.get_errno(), 'proc_pidinfo')
        if info[2] != pgid or info[3] == 5:  # changed group or SZOMB
            continue
        if pid == pgid:
            leader = True
        else:
            others = True
    return leader, others


def _group_live(pgid):
    # Do not reap the leader while descendants remain: the unreaped child pins
    # the session/group ID. Inspect numeric membership only, never argv or env.
    if sys.platform == 'darwin':
        return _darwin_group_live(pgid)
    table = subprocess.check_output(['/bin/ps', '-axo', 'pid=,pgid=,stat='], stdin=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL, text=True, env=_env(), timeout=2)
    leader = others = False
    for line in table.splitlines():
        pid, group, state = line.split()
        if int(group) == pgid and not state.startswith('Z'):
            if int(pid) == pgid:
                leader = True
            else:
                others = True
    return leader, others


def _monitor(db, proc, run_id, deadline, proof_fd, exited, lease):
    raw = bytearray()
    os.set_blocking(proof_fd, False)
    sent = None
    residual = False
    while True:
        if len(raw) <= _PROOF_LIMIT:
            with suppress(BlockingIOError):
                raw.extend(os.read(proof_fd, _PROOF_LIMIT + 1 - len(raw)))
        if exited.is_set():
            leader, others = _group_live(proc.pid)
            if not leader and not others:
                break
            residual = not leader and others
        if not sent:
            overdue = ticks() >= deadline
            try:
                row = _find(db, run_id)
                if overdue and row and row['phase'] == 'running':
                    with _transaction(db):
                        row = _stop(db, _find(db, run_id), 'DEADLINE_REACHED')
                cause = 'DEADLINE_REACHED' if overdue else None
                if (row and row['phase'] == 'stopping' and row['pgid'] == proc.pid
                        and row['stopCause'] == row['reasonCode'] == 'CANCEL_REQUESTED'):
                    cause = 'CANCEL_REQUESTED'
            except (sqlite3.Error, SheetError):
                # A locked or unavailable store cannot extend the command deadline.
                cause = 'DEADLINE_REACHED' if overdue else None
            if cause:
                if not exited.is_set():
                    leader, others = _group_live(proc.pid)
                    if not leader and not others:
                        break
                    residual = not leader and others
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                    sent = cause
                except ProcessLookupError:
                    pass
        time.sleep(0.1 if sent or exited.is_set() else min(0.1, max(0, deadline - ticks())))
    code = proc.wait(timeout=1)
    # A process that forked during the final snapshot may have escaped it.
    # Once reaped, the numeric ID alone is never enough authority to signal.
    try:
        os.killpg(proc.pid, 0)
    except ProcessLookupError:
        pass
    else:
        if any(_group_live(proc.pid)):
            return
    if len(raw) <= _PROOF_LIMIT:
        try:
            while len(raw) <= _PROOF_LIMIT:
                chunk = os.read(proof_fd, _PROOF_LIMIT + 1 - len(raw))
                if not chunk:
                    break
                raw.extend(chunk)
        except BlockingIOError:
            raw = b'?'  # Writer outlived the supervised group: no final frame proved.
    counts, complete = _proof(raw, run_id)
    if sent and (code == -signal.SIGKILL or residual):
        outcome, reason = ('stopped', 'USER_STOPPED') if sent == 'CANCEL_REQUESTED' else ('timedOut', 'DEADLINE_STOPPED')
    else:
        outcome, reason = _result(code, counts, complete, bool(raw))
    with _transaction(db):
        _finish(db, _find(db, run_id), reason, outcome, lease=lease, exitCode=code if code >= 0 else None,
                scopeComplete=int(complete), **(counts or {}))


def _launch(db, job, lease, read_fd, write_fd):
    run_id, plan = job['runId'], job['plan']
    reason = _recheck(job)
    exited = threading.Event()
    signal.signal(signal.SIGCHLD, lambda *_: exited.set())
    with _transaction(db):
        row = _find(db, run_id)
        if row['phase'] == 'stopping':
            reason = 'CANCELLED_BEFORE_START'
        elif row['phase'] != 'starting':
            return
        elif not 0 < job['expires'] - ticks() <= _LIMIT:
            reason = 'APPROVAL_EXPIRED'
        if reason:
            _finish(db, row, reason, lease=lease)
            return
        try:
            proc = subprocess.Popen(plan['argv'], cwd=plan['cwd'], env=_env(), start_new_session=True,
                                    stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                    pass_fds=(write_fd,))
        except OSError as exc:
            _finish(db, row, 'ACCESS_DENIED' if isinstance(exc, PermissionError) else 'SPAWN_FAILED', lease=lease)
            return
        deadline = ticks() + _LIMIT
        _change(db, row, phase='running', startedAt=_ms(), pgid=proc.pid)
    # The adapter cannot import a test until this frame, after the running commit.
    os.close(write_fd)
    with suppress(BrokenPipeError), proc.stdin:
        proc.stdin.write(json.dumps({'runId': run_id, 'fd': write_fd}).encode() + b'\n')
    _monitor(db, proc, run_id, deadline, read_fd, exited, lease)


def _worker():
    with sys.stdin.buffer as stream:
        frame = stream.readline(1048577)
    if not frame.endswith(b'\n'):
        return
    lease, job = json.loads(frame)
    if lease <= 2 or not os.path.samestat(os.fstat(lease), (_root() / 'supervisor.lock').lstat()):
        return
    os.set_inheritable(lease, False)
    fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
    boot = _boot()
    with _ledger() as db:
        with _transaction(db):
            row = _find(db, job['runId'])
            if (not row or row['phase'] != 'reserved' or row['boot'] != boot
                    or row['planDigest'] != _digest(job)):
                return
            _change(db, row, phase='starting')
        try:
            _launch(db, job, lease, *os.pipe())
        finally:
            os.close(lease)


if __name__ == '__main__':
    os.umask(0o077)
    _worker()
