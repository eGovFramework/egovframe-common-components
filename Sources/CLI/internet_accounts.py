"""Read local Internet Accounts service metadata and account-scoped counts only."""
import hashlib
import json
import plistlib
import re
import sqlite3
import sys
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path

if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from account_counts import account_counts


PROVIDERS = {
    'AppleAccount': 'iCloud', 'Google': 'Google', 'Exchange': 'Microsoft Exchange',
    'mso': 'Microsoft 365', 'Hotmail': 'Outlook', 'Yahoo': 'Yahoo!', 'aol': 'AOL',
    'IMAP': 'IMAP', 'IMAPMail': 'IMAP', 'POP': 'POP', 'CalDAV': 'CalDAV',
    'CardDAV': 'CardDAV', 'LDAP': 'LDAP', 'osxserver': 'macOS Server',
    'qq': 'QQ', '163': '163', '126': '126',
}
SERVICES = {
    'Mail': ('mail', '메일', '통'), 'Contacts': ('contacts', '연락처', '명'),
    'Calendars': ('calendar', '캘린더', '건'), 'Reminders': ('reminders', '미리 알림', '건'),
    'Notes': ('notes', '메모', '개'), 'Ubiquity': ('drive', 'iCloud Drive', '개'),
    'CloudPhotos': ('photos', 'iCloud 사진', '개'), 'SharedStreams': ('shared', '공유 앨범', '개'),
    'Bookmarks': ('bookmarks', 'Safari', '개'), 'Messages': ('messages', '메시지', '건'),
    'Boards': ('boards', 'Freeform', '개'), 'Home': ('home', '홈', '개'),
    'KeychainSync': ('passwords', '암호 및 키체인', '개'), 'Stocks': ('stocks', '주식', '개'),
    'DeviceLocator': ('find', '나의 Mac 찾기', '개'), 'Siri': ('siri', 'Siri', '건'),
    'PhoneFaceTime': ('phone', '전화 및 FaceTime', '건'), 'Shoebox': ('wallet', '지갑', '개'),
    'ImagePlayground': ('playground', 'Image Playground', '개'),
}
UNLINKED = '이 계정과 연결된 로컬 저장소를 확인하지 못했습니다.'
UNSUPPORTED = '서비스 설정만 확인할 수 있습니다.'


def _open(path):
    db = sqlite3.connect(path.as_uri() + '?mode=ro', uri=True, timeout=0.4)
    db.execute('PRAGMA query_only=ON')
    db.execute('BEGIN')
    return closing(db)


def _class_name(value):
    if isinstance(value, bytes):
        try:
            value = plistlib.loads(value)['$objects'][1]
        except (plistlib.InvalidFileException, KeyError, IndexError, TypeError, ValueError):
            return None
    if isinstance(value, str) and value.startswith('com.apple.Dataclass.'):
        return value.split('.')[-1]
    return None


def _classes(db, kind):
    # Core Data entity numbers vary by macOS release. Accept only the relationship names.
    pattern = rf'Z_(\d+){kind}DATACLASSES'
    table, = [t for t, in db.execute("SELECT name FROM sqlite_master WHERE type='table'")
              if re.fullmatch(pattern, t)]
    owner, target = [c for _, c, *_ in db.execute(f'PRAGMA table_info({table})')
                     if re.fullmatch(rf'Z_\d+{kind}(ACCOUNTS|DATACLASSES)', c)]
    if not owner.endswith('ACCOUNTS'):
        owner, target = target, owner
    result = defaultdict(set)
    for pk, raw in db.execute(f'SELECT j.{owner}, d.ZNAME FROM {table} j '
                              f'LEFT JOIN ZDATACLASS d ON d.Z_PK=j.{target}'):
        result[pk].add(_class_name(raw))
    return result


def _index(db):
    enabled = _classes(db, 'ENABLED')
    available = _classes(db, 'PROVISIONED')
    providers = {'com.apple.account.' + k: v for k, v in PROVIDERS.items()}
    # Do not return usernames to Python, even for unrecognized or malformed addresses.
    roots = db.execute(f'''SELECT a.Z_PK, t.ZIDENTIFIER, a.ZACTIVE,
        CASE WHEN a.ZUSERNAME LIKE '___%@_%._%' AND a.ZUSERNAME GLOB '[A-Za-z0-9]*'
             THEN substr(a.ZUSERNAME,1,1) || '•••@•••' ELSE '' END
        FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON t.Z_PK=a.ZACCOUNTTYPE
        WHERE a.ZPARENTACCOUNT IS NULL AND a.ZVISIBLE=1 AND coalesce(t.ZOBSOLETE,0)=0
          AND t.ZIDENTIFIER IN ({','.join('?' for _ in providers)}) ORDER BY a.Z_PK''',
                       tuple(providers)).fetchall()
    accounts, keys = [], {}
    labels = Counter()
    for root, kind, active, mask in roots:
        members = db.execute('''WITH RECURSIVE family(pk) AS (
            SELECT ? UNION SELECT a.Z_PK FROM ZACCOUNT a JOIN family f ON a.ZPARENTACCOUNT=f.pk)
            SELECT a.Z_PK, a.ZIDENTIFIER, a.ZACTIVE FROM family f JOIN ZACCOUNT a ON a.Z_PK=f.pk''',
                             (root,)).fetchall()
        links = {k for _, k, _ in members if k}
        root_key = next(k for pk, k, _ in members if pk == root)
        ident = hashlib.sha256(f'internet-account:{root}:{root_key}'.encode()).hexdigest()[:20]
        keys[ident] = links
        provider = providers[kind]
        label = mask or provider
        labels[label] += 1
        if labels[label] > 1:
            label += f' · {labels[label]}'
        services = []
        for name, (sid, title, unit) in SERVICES.items():
            states = []
            for pk, _, on in members:
                if name in enabled[pk]:
                    states.append(bool(on) if on in (0, 1) else None)
                elif name in available[pk]:
                    states.append(None if None in enabled[pk] else False)
                if pk == root and states:
                    break  # Parent preferences override stale child records.
            if not states:
                continue
            state = True if True in states else None if None in states else False
            if active != 1:
                state = False if active == 0 else None
            services.append(dict(id=sid, label=title, active=state, count=None, unit=unit,
                                 note=UNSUPPORTED))
        accounts.append(dict(id=ident, label=label, provider=provider, services=services))
    # A reused key is never evidence of ownership by either account.
    owners = Counter(k for group in keys.values() for k in {v.casefold() for v in group})
    for group in keys.values():
        group.difference_update([k for k in group if owners[k.casefold()] != 1])
    return accounts, keys


def _mail(db, keys):
    # Only compare the URL authority. Paths can contain private mailbox names.
    rows = db.execute(f'''WITH boxes AS (
        SELECT ROWID AS box, substr(url,instr(url,'://')+3) AS tail FROM mailboxes
        WHERE instr(url,'://')>0), linked AS (
        SELECT box FROM boxes WHERE lower(substr(tail,1,instr(tail||'/', '/')-1))
        IN ({','.join('?' for _ in keys)}))
        SELECT count(m.ROWID) FROM linked b LEFT JOIN messages m
        ON m.mailbox=b.box AND m.deleted=0 HAVING count(b.box)>0''', keys).fetchone()
    return rows[0] if rows else None


def _notes(db, keys):
    # Core Data numbers ICNote's account relation differently across releases.
    fields = [r[1] for r in db.execute('PRAGMA table_info(ZICCLOUDSYNCINGOBJECT)')]
    relation = fields[fields.index('ZFOLDER') - 1]
    if not re.fullmatch('ZACCOUNT[0-9]*', relation):
        raise ValueError
    row = db.execute(f'''SELECT count(n.Z_PK) FROM ZICCLOUDSYNCINGOBJECT a
        LEFT JOIN ZICCLOUDSYNCINGOBJECT n ON n.{relation}=a.Z_PK
          AND n.Z_ENT=(SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME='ICNote')
          AND coalesce(n.ZMARKEDFORDELETION,0)=0
        WHERE a.Z_ENT=(SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME='ICAccount')
          AND coalesce(a.ZMARKEDFORDELETION,0)=0
          AND lower(a.ZIDENTIFIER) IN ({','.join('?' for _ in keys)})
          AND EXISTS (SELECT 1 FROM Z_PRIMARYKEY WHERE Z_NAME='ICNote')
        HAVING count(a.Z_PK)>0''', keys).fetchone()
    return row[0] if row else None


def _local_counts(library, sid, selected, keys):
    if not selected:
        return
    try:
        if sid == 'mail':
            versions = [p for p in (library / 'Mail').iterdir() if re.fullmatch('V[0-9]+', p.name)]
            if not versions:
                raise FileNotFoundError
            path = max(versions, key=lambda p: int(p.name[1:])) / 'MailData/Envelope Index'
            query, detail = _mail, '로컬 Mail 색인 · 삭제 표시 제외'
        else:
            path = library / 'Group Containers/group.com.apple.notes/NoteStore.sqlite'
            query, detail = _notes, '로컬 메모 저장소 · 삭제 표시 제외'
        path.stat()
        with _open(path) as db:
            for aid, service in selected.items():
                group = tuple(k.lower() for k in keys[aid])
                count = query(db, group) if group else None
                service.update(count=count, note=detail if count is not None else UNLINKED)
        return
    except FileNotFoundError:
        reason = '로컬 저장소를 찾지 못했습니다.'
    except (OSError, sqlite3.OperationalError) as error:
        reason = ('저장소 구조를 지원하지 않습니다.' if 'no such' in str(error)
                  else '저장소에 접근할 수 없습니다. 읽기 권한이나 사용 상태를 확인하세요.')
    except (sqlite3.Error, ValueError):
        reason = '저장소 구조를 지원하지 않습니다.'
    for service in selected.values():
        if service['count'] is None:
            service['note'] = reason


def snapshot(library):
    try:
        with _open(library / 'Accounts/Accounts4.sqlite') as db:
            accounts, keys = _index(db)
    except (OSError, sqlite3.Error, ValueError):
        return dict(accounts=[], notice='인터넷 계정 목록을 읽지 못했습니다. 접근 권한과 macOS 버전을 확인하세요.')
    if not accounts:
        return dict(accounts=[], notice='표시할 인터넷 계정이 없습니다.')
    selected = defaultdict(dict)
    for account in accounts:
        for service in account['services']:
            selected[service['id']][account['id']] = service
    for sid in ('mail', 'notes'):
        _local_counts(library, sid, selected[sid], keys)
    if any(selected[s] for s in ('contacts', 'calendar', 'reminders')):
        for aid, counts in account_counts(keys).items():
            for sid, value in counts.items():
                if aid in selected[sid]:
                    selected[sid][aid].update(count=value['count'], note=value['reason'])
    return dict(accounts=accounts, notice='설정의 활성 상태와 이 Mac에 저장된 건수입니다. 서버의 전체 건수와 다를 수 있습니다.')


if __name__ == '__main__':
    print(json.dumps(snapshot(Path.home() / 'Library'), ensure_ascii=False))
