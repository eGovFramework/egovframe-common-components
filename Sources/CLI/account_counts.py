"""Local Internet Accounts counts. Only join keys and aggregates leave SQLite."""
from contextlib import closing
from pathlib import Path
import sqlite3
from uuid import UUID


LIBRARY = Path.home() / 'Library'
MISSING = '로컬 저장소 없음'
DENIED = '저장소 접근 권한 없음'
UNLINKED = '계정 연결 정보 없음'
AMBIGUOUS = '계정 연결 중복'
SCHEMA = '지원하지 않는 저장소 형식'

# Calendar.sqlitedb stores events as type 2. Count records, not expanded occurrences.
EVENTS = '''
    SELECT s.external_id, COUNT(i.ROWID)
    FROM Store s LEFT JOIN Calendar c ON c.store_id = s.ROWID
    LEFT JOIN CalendarItem i ON i.calendar_id = c.ROWID
        AND i.entity_type = 2 AND COALESCE(i.hidden, 0) = 0
    WHERE s.external_id IS NOT NULL
    GROUP BY s.external_id
'''
CONTACTS = '''
    SELECT COUNT(r.Z_PK) FROM Z_PRIMARYKEY p
    LEFT JOIN ZABCDRECORD r ON r.Z_ENT = p.Z_ENT
    WHERE p.Z_NAME = 'ABCDContact' GROUP BY p.Z_ENT
'''
REMINDERS = '''
    SELECT a.ZIDENTIFIER, COUNT(r.Z_PK)
    FROM Z_PRIMARYKEY p JOIN ZREMCDOBJECT a ON a.Z_ENT = p.Z_ENT
    LEFT JOIN ZREMCDREMINDER r ON r.ZACCOUNT = a.Z_PK
        AND COALESCE(r.ZMARKEDFORDELETION, 0) = 0
    WHERE p.Z_NAME = 'REMCDAccount' AND COALESCE(a.ZMARKEDFORDELETION, 0) = 0
    GROUP BY a.Z_PK
'''


def _key(value):
    # Reminders uses binary UUIDs; other stores use UUID strings or opaque keys.
    if isinstance(value, bytes) and len(value) == 16:
        return str(UUID(bytes=value))
    if isinstance(value, str) and value:
        if len(value) == 36:
            try:
                return str(UUID(value))
            except ValueError:
                pass
        return value
    return None


def _failure(error):
    if isinstance(error, PermissionError):
        return DENIED
    if isinstance(error, FileNotFoundError):
        return MISSING
    if isinstance(error, sqlite3.Error):
        message = str(error).lower()
        if 'locked' in message or 'busy' in message:
            return '저장소 사용 중'
        if 'no such' in message or 'not a database' in message:
            return SCHEMA
        if 'permission' in message or 'authorization' in message:
            return DENIED
    return '저장소 읽기 실패'


def _query(path, sql):
    path.stat()  # Preserve ENOENT/EPERM before SQLite folds them into CANTOPEN.
    with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True, timeout=0.2)) as db:
        db.execute('PRAGMA trusted_schema = OFF')
        return db.execute(sql).fetchall()


def _sources(service, directory, owners):
    if service == 'calendar':
        yield directory / 'Calendar.sqlitedb', None
        return
    for entry in directory.iterdir():
        if entry.is_symlink():
            continue
        if service == 'contacts':
            key = _key(entry.name)
            if key in owners:
                yield entry / 'AddressBook-v22.abcddb', key
        elif entry.name.startswith('Data-') and entry.suffix == '.sqlite':
            yield entry, None


def _counts(service, directory, owners):
    counts, failures = {}, {}
    fallback = MISSING
    try:
        for path, source in _sources(service, directory, owners):
            if fallback == MISSING:
                fallback = UNLINKED
            try:
                if source is not None:
                    rows = _query(path, CONTACTS)
                    if len(rows) != 1:
                        failures[source] = SCHEMA
                        continue
                    rows = [(source, rows[0][0])]
                else:
                    rows = _query(path, EVENTS if service == 'calendar' else REMINDERS)
            except (OSError, sqlite3.Error) as error:
                if source is not None:
                    failures[source] = _failure(error)
                else:
                    fallback = _failure(error)
                continue
            for raw, count in rows:
                key = _key(raw)
                if key not in owners:
                    continue
                if key in counts:
                    failures[key] = AMBIGUOUS
                counts[key] = count
    except OSError as error:
        fallback = _failure(error)
    return counts, failures, fallback


def account_counts(keys: dict[str, set[str]]) -> dict[str, dict[str, dict]]:
    """Return counts or an explicit unavailable reason for each opaque account ID."""
    result = {account: {} for account in keys}
    if not result:
        return result
    links = {account: {_key(k) for k in values if k} for account, values in keys.items()}
    owners = {}
    for account, identifiers in links.items():
        for key in identifiers:
            if owners.setdefault(key, account) != account:
                owners[key] = None
    groups = LIBRARY / 'Group Containers'
    for service, directory in (
        ('contacts', LIBRARY / 'Application Support/AddressBook/Sources'),
        ('calendar', groups / 'group.com.apple.calendar'),
        ('reminders', groups / 'group.com.apple.reminders/Container_v1/Stores'),
    ):
        counts, failures, fallback = _counts(service, directory, owners)
        for account, identifiers in links.items():
            matched = identifiers.intersection(counts)
            reason = next((failures[k] for k in identifiers if k in failures), '')
            if any(owners[k] is None for k in matched):
                reason = AMBIGUOUS
            if not matched and not reason:
                reason = fallback if identifiers else UNLINKED
            result[account][service] = {
                'count': None if reason else sum(counts[k] for k in matched),
                'reason': reason,
            }
    return result
