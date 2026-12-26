#!/usr/bin/python3
"""Local device operations. All requests, including pairing codes, arrive on stdin."""
import contextlib
import fcntl
import hashlib
import ipaddress
import json
import os
import plistlib
import re
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from pathlib import Path

ROOT = Path.home() / 'Library/Application Support/MARU WorkBench/DeviceDesk'
SC = '/usr/sbin/scutil'
SHARE = '/usr/sbin/sharing'
FIELDS = ('ComputerName', 'LocalHostName', 'HostName')
LABEL = re.compile(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?')
TOOLS = ['/opt/homebrew/bin', '/usr/local/bin', str(Path.home() / 'Library/Android/sdk/platform-tools')]


class Denied(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Denied(reason)


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def run(*args, data=None, timeout=6, optional=False):
    try:
        p = subprocess.run(args, input=data or '', capture_output=True, text=True, errors='replace',
                           timeout=timeout, env=dict(os.environ, LC_ALL='C', LANG='C'))
    except (OSError, subprocess.TimeoutExpired):
        if optional:
            return None
        raise Denied('도구를 실행하지 못했거나 응답 시간이 지났습니다. 실제 상태를 다시 확인하세요.')
    if p.returncode:
        if optional:
            return None
        if args == (SC, '--get', 'HostName') and 'not set' in p.stdout + p.stderr:
            return ''
        raise Denied('승인이 취소되었거나 정책·권한·연결 상태가 작업을 허용하지 않습니다.')
    return p.stdout.rstrip('\n')


def json_file(file, default):
    return json.loads(file.read_text()) if file.exists() else default


def save(file, value):
    with tempfile.NamedTemporaryFile(dir=file.parent, mode='w', delete=False) as fp:
        json.dump(value, fp)
    os.replace(fp.name, file)


@contextlib.contextmanager
def exclusive(name):
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (ROOT / name).open('a') as fp:
        try:
            fcntl.flock(fp, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Denied('이미 작업 중입니다. 이전 작업을 먼저 종료하세요.')
        yield


def valid_name(field, value):
    require(field in FIELDS and isinstance(value, str), '허용되지 않은 이름 항목입니다.')
    if field == 'ComputerName':
        require(value and value == value.strip() and value.isprintable() and len(value.encode()) <= 255,
                '기기 이름은 앞뒤 공백 없이 1~255바이트로 입력하세요.')
    elif field == 'LocalHostName':
        require(LABEL.fullmatch(value), '영문·숫자·중간 하이픈으로 1~63자만 입력하세요. .local은 제외합니다.')
    else:
        require(len(value) <= 253 and all(LABEL.fullmatch(x) for x in value.split('.')) and
                not value.split('.')[-1].isdigit(), '올바른 호스트 이름 또는 FQDN을 입력하세요.')


def names():
    return {k: run(SC, '--get', k) for k in FIELDS}


def resolve(local):
    result = run('/usr/bin/dscacheutil', '-q', 'host', '-a', 'name', local + '.local', timeout=12)
    return re.findall(r'^(?:ipv6_|ip_)address:\s*(\S+)', result, re.M)


def managed():
    # Managed preferences are read only. Enrollment alone is not a restriction.
    prefs = {}
    for domain in ('com.apple.applicationaccess', 'com.apple.systempreferences', 'com.apple.screensharing'):
        file = Path('/Library/Managed Preferences') / (domain + '.plist')
        if file.is_file():
            try:
                prefs.update(plistlib.loads(file.read_bytes()))
            except (OSError, plistlib.InvalidFileException):
                prefs['unknown'] = True
    return prefs


def acl(path):
    try:
        st = os.stat(path, follow_symlinks=False)
        listing = run('/bin/ls', '-lde', path, optional=True)
        if listing is None:
            return None
        return dict(uid=st.st_uid, mode=st.st_mode & 0o777, dev=st.st_dev, inode=st.st_ino,
                    rules=listing.splitlines()[1:])
    except OSError:
        return None


def share_flag(value):
    require(value in (0, 1, '0', '1'), '공유 설정 값을 확인할 수 없습니다.')
    return value in (1, '1')


def shares(raw=None, *, inspect_paths=True):
    records = json.loads(raw if raw is not None else run(SHARE, '-l', '-f', 'json'))
    return {key: dict(name=v['smb_name'], path=v['path'], guest=share_flag(v['smb_guest_access']),
                      readOnly=share_flag(v['smb_read_only']), sealed=share_flag(v['smb_sealed']),
                      shared=share_flag(v['smb_shared']), acl=acl(v['path']) if inspect_paths else None)
            for key, v in records.items()}


def sharing_restricted(policy, pref):
    return (policy.get(pref) is False or policy.get('unknown') or
            'sharing' in str(policy.get('DisabledPreferencePanes', [])).lower())


def services(policy):
    labels = {'smb': 'smbd', 'screen': 'screensharing', 'remote': 'RemoteDesktop.PrivilegeProxy',
              'ssh': 'sshd', 'events': 'AEServer', 'internet': 'InternetSharing',
              'cache': 'AssetCache', 'printer': 'org.cups.cupsd'}
    controls = {'smb': 'allowFileSharing', 'screen': 'allowScreenSharing', 'remote': 'allowRemoteManagement',
                'ssh': 'allowRemoteLogin', 'events': 'allowRemoteAppleEvents', 'internet': 'allowInternetSharing',
                'cache': 'allowContentCaching', 'printer': 'allowPrinterSharing', 'bluetooth': 'allowBluetoothSharing',
                'media': 'allowMediaSharing'}
    disabled = run('/bin/launchctl', 'print-disabled', 'system', optional=True) or ''
    rows = {}
    for key, pref in controls.items():
        label = labels.get(key, '')
        label = label if label.startswith('org.') else 'com.apple.' + label
        state = '확인 제한'
        if sharing_restricted(policy, pref):
            state = '조직 정책으로 관리'
        elif key in labels:
            match = re.search('"' + re.escape(label) + r'"\s*=>\s*(enabled|disabled)', disabled)
            if match:
                state = '서비스 활성' if match[1] == 'enabled' else '서비스 비활성'
            elif run('/bin/launchctl', 'print', 'system/' + label, optional=True) is not None:
                state = '서비스 등록됨'
        rows[key] = state
    printer = run('/usr/sbin/cupsctl', '-h', 'localhost', optional=True, timeout=2)
    if printer is not None and '조직' not in rows['printer']:
        rows['printer'] = '서비스 활성' if '_share_printers=1' in printer else '서비스 비활성'
    if not Path('/System/Applications/Music.app').exists():
        rows['media'] = '미지원'
    if not Path('/System/Library/Frameworks/IOBluetooth.framework').exists():
        rows['bluetooth'] = '미지원'
    return rows


ACCOUNT_GROUPS = {'ssh': 'com.apple.access_ssh', 'screen': 'com.apple.access_screensharing',
                  'events': 'com.apple.access_remote_ae', 'smb': 'com.apple.access_smb',
                  'remote': 'com.apple.local.ard_admin'}


def service_members(key):
    return run('/usr/bin/dscl', '.', '-read', '/Groups/' + ACCOUNT_GROUPS[key], 'GroupMembership', optional=True)


def service_detail(key):
    lines = []
    if key in ACCOUNT_GROUPS:
        group = ACCOUNT_GROUPS[key]
        members = service_members(key)
        lines.append((group + ' · ' + members) if members else '제한 그룹 미확인 · 모든 사용자 허용 여부를 설정에서 확인하세요.')
        port = {'ssh': 22, 'screen': 5900, 'events': 3031, 'smb': 445, 'remote': 3283}[key]
        try:
            with socket.create_connection(('127.0.0.1', port), timeout=1):
                lines.append(f'이 Mac의 TCP {port} 응답 · 원격 접근은 별도 시험 필요')
        except OSError:
            lines.append(f'이 Mac의 TCP {port} 응답 없음 · 서비스 설정과 방화벽을 확인하세요.')
    elif key == 'internet':
        ports = run('/usr/sbin/networksetup', '-listallhardwareports', optional=True) or ''
        lines.extend(x for x in ports.splitlines() if x.startswith(('Hardware Port:', 'Device:')))
    elif key == 'printer':
        lines.append(run('/usr/bin/lpstat', '-p', optional=True) or '연결된 프린터 없음 또는 확인 제한')
    elif key == 'cache':
        cache = run('/usr/bin/AssetCacheManagerUtil', 'status', optional=True)
        if cache:
            lines.extend(x for x in cache.splitlines() if re.match(r'\s*(Active|CacheFree|CacheLimit|CacheUsed|DataPath|StartupStatus|RestrictedMedia)', x))
        fs = os.statvfs('/')
        free = fs.f_bavail * fs.f_frsize
        lines.append(f'시동 볼륨 여유 {free / 2**30:.1f} GB' + (' · 저장공간 부족' if free < 10 * 2**30 else ''))
        if not cache:
            lines.append('캐시 용량과 저장 볼륨은 관리자 승인 후 시스템 설정에서 확인하세요.')
    elif key == 'bluetooth':
        data = run('/usr/sbin/system_profiler', 'SPBluetoothDataType', '-json', optional=True, timeout=10)
        if data:
            for item in json.loads(data).get('SPBluetoothDataType', []):
                state = item.get('controller_properties', {}).get('controller_state')
                if state:
                    lines.append('Bluetooth · ' + ('켜짐' if state.endswith('_on') else '꺼짐'))
    elif key == 'media':
        lines.append('음악 보관함 폴더 있음' if (Path.home() / 'Music/Music').is_dir() else '로컬 음악 보관함 확인 제한')
    else:
        raise Denied('공유 종류를 확인하세요.')
    return dict(detail='\n'.join(lines) or '확인 제한 · 시스템 설정에서 확인하세요.')


def scope(folders, states):
    result = {k for k, v in states.items() if v in ('서비스 활성', '서비스 등록됨')}
    result.update(k + '-enabled' for k, v in states.items() if v == '서비스 활성')
    for key, row in folders.items():
        if not row['shared']:
            continue
        prefix = digest([key, row['path'], row['name']])
        result.add(prefix)
        if row['guest']:
            result.add(prefix + '-guest')
        if not row['readOnly']:
            result.add(prefix + '-write')
        if not row['sealed']:
            result.add(prefix + '-plain')
        info = row['acl']
        if info:
            for bit in range(9):
                if info['mode'] & (1 << bit):
                    result.add('acl:' + prefix + str(bit))
            result.update('acl:' + prefix + digest(rule.split(': ', 1)[-1]) for rule in info['rules'] if ' allow ' in rule)
    return sorted(result)


def latest_change(log):
    return next((entry for entry in log if not entry.get('restored') and not entry.get('undone')), None)


def sharing_scope(folders, states):
    exposure = scope(folders, states)
    for key in ACCOUNT_GROUPS:
        if key in exposure:
            members = service_members(key)
            if members is None:
                exposure.append(key + '-unrestricted-or-unknown')
            else:
                exposure.extend(digest([key, member]) for member in members.partition(':')[2].split())
    return exposure


def recovery_label(entry):
    if not entry:
        return ''
    req = entry['inverse']
    if req['action'] == 'rename':
        field = req['field']
        return f'{field} · {req["before"][field] or "자동"} → {req["value"] or "자동"}'
    mode = req['mode']
    if mode == 'remove':
        return f'{req["key"]} · 공유 해제 · 파일과 ACL 유지'
    if mode in ('grant', 'revoke'):
        operation = '권한 추가' if mode == 'grant' else '권한 회수'
        return ' · '.join([req['key'], operation, '그룹' if req['group'] else '사용자', req['account'],
                           '읽기' if req['readOnly'] else '읽기·쓰기'])
    return ' · '.join([req['key'] + ' → ' + req['name'], '공유 활성화' if req['shared'] else '공유 중지',
                       '읽기 전용' if req['readOnly'] else '쓰기 허용', '게스트 허용' if req['guest'] else '게스트 차단',
                       '암호화 필수' if req['sealed'] else '암호화 선택'])


def snapshot():
    policy = managed()
    folders = shares()
    states = services(policy)
    current = names()
    recent = json_file(ROOT / 'changes.json', [])
    undo = latest_change(recent)
    return dict(names=current, effective=socket.gethostname(), folders=folders, services=states,
                restricted=policy.get('allowDeviceNameModification') is False or bool(policy.get('unknown')),
                scope=sharing_scope(folders, states), history=[x['description'] for x in recent],
                undo=undo['id'] if undo else '', undoLabel=recovery_label(undo))


def admin(command, guard, protect=False):
    # No caller-supplied script, executable or switch. Recheck after the OS password dialog.
    script = 'set -eu; export LC_ALL=C; ' + guard + ' || exit 75; '
    if protect:
        script += ('sessions=$(/usr/sbin/lsof -nP -iTCP -sTCP:ESTABLISHED 2>&1) || '
                   '{ test "$?" = 1 && test -z "$sessions" || exit 76; }; '
                   'if printf "%s\\n" "$sessions" | /usr/bin/grep -Eq ":(22|445|548|5900|3283)->"; then exit 76; fi; ')
    script += 'exec ' + shlex.join(command)
    apple = 'on run argv\n do shell script (item 1 of argv) with administrator privileges\nend run'
    run('/usr/bin/osascript', '-e', apple, script, timeout=180)


def name_guard(before):
    checks = []
    for k, v in before.items():
        if v:
            checks.append('test "$(/usr/sbin/scutil --get ' + k + ')" = ' + shlex.quote(v))
        else:
            checks.append('test "$(/usr/sbin/scutil --get HostName 2>&1)" = "HostName: not set"')
    return ' && '.join(checks)


def name_inverse(baseline, actual, preferred):
    # The OS may adjust Bonjour when ComputerName changes. Each recovery is
    # reviewed separately, against the complete snapshot read after the last step.
    changed = [key for key in FIELDS if baseline[key] != actual[key]]
    if not changed:
        return None
    field = preferred if preferred in changed else changed[0]
    return dict(action='rename', field=field, before=actual, value=baseline[field],
                automatic=not baseline[field], baseline=baseline)


def rename(req):
    field = req['field']
    require(field in FIELDS, '이름 항목 오류')
    before = names()
    require(before == req['before'], '이름이 변경되었습니다. 다시 조회하세요.')
    policy = managed()
    require(policy.get('allowDeviceNameModification') is not False and not policy.get('unknown'), '조직 정책을 확인하세요.')
    value = req['value']
    if not (field == 'HostName' and req.get('automatic') and value == ''):
        valid_name(field, value)
    require(before[field] != value, '변경할 값이 없습니다.')
    if field == 'LocalHostName' and before[field].lower() != value.lower():
        require(not resolve(value), '이미 응답하는 .local 이름입니다. 다른 이름을 선택하세요.')
    admin([SC, '--set', field, value], name_guard(before))
    actual = names()
    require(actual != before, '반영되지 않았습니다. 관리 정책을 확인하세요.')
    old = before[field] or '자동'
    new = actual[field] or '자동'
    description = f'{field} · {old} → {new}'
    if value != actual[field]:
        description += ' · 요청과 실제 이름이 다릅니다. 충돌·정책을 확인하세요.'
    for key in FIELDS:
        if key != field and before[key] != actual[key]:
            description += f' · {key}: {before[key] or "자동"} → {actual[key] or "자동"}'
    if before['LocalHostName'] != actual['LocalHostName']:
        try:
            if not resolve(actual['LocalHostName']):
                description += ' · 새 Bonjour 경로 응답 없음'
            if resolve(before['LocalHostName']):
                description += ' · 기존 경로 응답 있음'
        except Denied:
            description += ' · Bonjour 경로 확인 제한'
    return dict(description=description, inverse=name_inverse(before, actual, field))


def folder_guard(raw, path, info):
    # Dictionary order is not stable across separate invocations of sharing.
    canonical = run('/usr/bin/plutil', '-convert', 'xml1', '-o', '-', '--', '-', data=raw)
    guard = ('test "$(/usr/sbin/sharing -l -f json | /usr/bin/plutil -convert xml1 -o - -- -)" = '
             + shlex.quote(canonical))
    if info:
        expected = f"{info['dev']}:{info['inode']}:{info['uid']}:{info['mode']:o}"
        guard += ' && test "$(/usr/bin/stat -f %d:%i:%u:%Lp ' + shlex.quote(path) + ')" = ' + shlex.quote(expected)
        listing = run('/bin/ls', '-lde', path)
        require(listing.splitlines()[1:] == info['rules'], '접근 권한이 바뀌었습니다.')
        guard += ' && test "$(/bin/ls -lde ' + shlex.quote(path) + ')" = ' + shlex.quote(listing)
    return guard


def validate_share_name(value):
    require(isinstance(value, str) and re.fullmatch(r'[^-\s/\\:][^/\\:\n]{0,79}', value)
            and value.isprintable() and value == value.strip() and value not in ('.', '..'), '공유 이름을 확인하세요.')


def share_key(value):
    return unicodedata.normalize('NFC', value).casefold()


def acl_command(mode, kind, account, rights, rules, path, index=None):
    # +a merges with an existing ACE; -a subtracts even from inherited
    # entries. Use an exact, guarded position so undo never removes old rights.
    entries = []
    for position, line in enumerate(rules):
        match = re.fullmatch(r'\s*(\d+): (.+?) (inherited )?(allow|deny) (\S+)', line)
        require(match and int(match[1]) == position, 'ACL 순서를 확인할 수 없습니다. 시스템 설정에서 검토하세요.')
        entries.append((match[2], bool(match[3]), match[4], set(match[5].split(','))))
    subject = f'{kind}:{account}'
    expected = (subject, False, 'allow', set(rights.split(',')))
    matches = [i for i, entry in enumerate(entries) if entry == expected]
    if mode == 'revoke':
        if index is None and len(matches) == 1:
            index = matches[0]
        require(index in matches, '정확히 일치하는 직접 허용 권한만 회수할 수 있습니다. 상속 권한은 유지합니다.')
        return ['/bin/chmod', '-a#', str(index), path], index
    if index is None:
        require(not matches, '이미 동일한 직접 허용 권한이 있습니다.')
        index = next((i for i, entry in enumerate(entries) if entry[1] or entry[2] == 'allow'), len(entries))
    require(isinstance(index, int) and 0 <= index <= len(entries), '복구할 ACL 위치가 변경되었습니다.')
    return ['/bin/chmod', '+a#', str(index), f'{subject} allow {rights}', path], index


def folder_change(req, *, restoring=False):
    require(req.get('localRecovery') is True and not os.getenv('SSH_CONNECTION'), '현장 확인과 대체 연결이 필요합니다.')
    require(not sharing_restricted(managed(), 'allowFileSharing'), '조직 정책을 확인하세요.')
    key, mode = req['key'], req['mode']
    validate_share_name(key)
    raw = run(SHARE, '-l', '-f', 'json')
    current = shares(raw)
    prior = current.get(key)
    require(prior == req.get('prior'), '공유 또는 폴더 권한이 변경되었습니다. 다시 조회하세요.')
    path = prior['path'] if prior else req['path']
    info = acl(path)
    require(info and info == req.get('info') and os.path.isabs(path) and os.path.realpath(path) == path
            and os.path.isdir(path) and path != '/' and path.isprintable(),
            '폴더가 분리되었거나 경로·권한이 변경되었습니다.')
    guard = folder_guard(raw, path, info)
    undo = dict(action='folder', key=key, path=path, localRecovery=True)
    if mode == 'remove':
        require(prior and info['uid'] == os.getuid(), '직접 복구할 수 없는 공유입니다. 시스템 설정에서 해제하세요.')
        validate_share_name(prior['name'])
        command = [SHARE, '-r', key]
        undo.update(mode='add', **prior)
    elif mode in ('add', 'edit'):
        require((mode == 'add') == (prior is None), '공유 이름이 중복되거나 사라졌습니다.')
        name = req.get('name', prior['name'] if prior else key)
        validate_share_name(name)
        if prior:
            validate_share_name(prior['name'])
        require(not any(k != key and (share_key(v['name']) == share_key(name) or share_key(k) == share_key(key)
                        or v['path'] == path) for k, v in current.items()), '이미 공유된 경로 또는 이름입니다.')
        policy = dict(shared=req.get('shared', True), readOnly=req['readOnly'], guest=req['guest'], sealed=req.get('sealed', True))
        require(all(isinstance(v, bool) for v in policy.values()), '공유 설정 값을 확인하세요.')
        exposing = policy['shared'] and (not prior or not prior['shared'])
        expanded = (exposing and (info['mode'] & 0o077 or any(' allow ' in x for x in info['rules']))) or any(
            policy[k] == risky and (exposing or not prior or prior[k] != risky)
            for k, risky in [('readOnly', False), ('guest', True), ('sealed', False)])
        require(not expanded or req.get('expand') is True, '게스트·쓰기·암호화 해제·기존 권한 공개를 별도로 승인하세요.')
        if not prior:
            require(info['uid'] == os.getuid(), '본인 소유 폴더만 추가할 수 있습니다.')
            command = [SHARE, '-a', path, '-n', key]
            undo.update(mode='remove')
        else:
            require(name != prior['name'] or any(prior[k] != v for k, v in policy.items()), '변경할 값이 없습니다.')
            command = [SHARE, '-e', key]
            undo.update(mode='edit', **prior)
        command += ['-S', name, '-s', '001' if policy['shared'] else '000', '-g', '001' if policy['guest'] else '000',
                    '-R', '1' if policy['readOnly'] else '0', '-E', '1' if policy['sealed'] else '0']
    else:
        require(prior and mode in ('grant', 'revoke') and req.get('expand') is True, '계정 권한 변경을 별도로 승인하세요.')
        require(info['uid'] == os.getuid(), '본인 소유 폴더의 권한만 변경할 수 있습니다.')
        account = req['account']
        require(re.fullmatch('[a-zA-Z_][a-zA-Z0-9_.-]{0,63}', account) and account not in ('everyone', 'root'), '지정 계정만 허용됩니다.')
        kind = 'group' if req.get('group') else 'user'
        record = run('/usr/bin/dscacheutil', '-q', kind, '-a', 'name', account)
        require(re.findall(r'^name: (\S+)', record, re.M) == [account], '계정·그룹의 대표 짧은 이름을 확인하세요.')
        rights = 'list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit'
        if not req['readOnly']:
            require(mode == 'revoke' or not prior['readOnly'] or restoring, '먼저 공유의 읽기 전용 제한을 검토하세요.')
            rights += ',add_file,add_subdirectory,delete_child,writeattr,writeextattr'
        command, index = acl_command(mode, kind, account, rights, info['rules'], path, req.get('aclIndex') if restoring else None)
        undo.update(mode='revoke' if mode == 'grant' else 'grant', group=kind == 'group', account=account,
                    readOnly=req['readOnly'], aclIndex=index)
    admin(command, guard, protect=True)
    after = shares().get(key)
    require(after != prior, '공유 변경을 확인하지 못했습니다. 다시 조회하세요.')
    undo.update(prior=after, info=acl(path))
    title = {'remove': '공유 해제', 'add': '공유 추가', 'edit': 'SMB 변경', 'grant': '접근 허용', 'revoke': '허용 취소'}[mode]
    if mode in ('add', 'edit'):
        if prior and name != prior['name']:
            title += f' · {prior["name"]} → {name}'
        if not policy['shared']:
            title += ' · 공유 중지'
        if not after or after['name'] != name or any(after[k] != v for k, v in policy.items()):
            title += ' · 요청 범위 불일치, 즉시 복구를 검토하세요'
    if mode in ('grant', 'revoke'):
        title += ' · ' + account + (' 읽기' if req['readOnly'] else ' 읽기·쓰기')
    return dict(description=f'{title} · {key}', inverse=undo)


def change(req):
    with exclusive('mac.lock'):
        file = ROOT / 'changes.json'
        log = json_file(file, [])
        restore = req['action'] == 'restore'
        if restore:
            original = latest_change(log)
            require(original and original['id'] == req['id'], '복구 대상이 변경되었습니다.')
            req = dict(original['inverse'], expand=req.get('expand', False), localRecovery=req.get('localRecovery', False))
            original['undone'] = True
        entry = rename(req) if req['action'] == 'rename' else folder_change(req, restoring=restore)
        entry.update(id=os.urandom(16).hex(), restored=restore)
        if restore and req['action'] == 'rename' and 'baseline' in req:
            remaining = name_inverse(req['baseline'], entry['inverse']['before'], req['field'])
            if remaining:
                entry.update(restored=False, inverse=remaining)
                entry['description'] += f' · 추가 복구 필요: {remaining["field"]} → {remaining["value"] or "자동"}'
        entry['description'] = time.strftime('%m/%d %H:%M · ') + ('복구 · ' if restore else '') + entry['description']
        save(file, [entry] + log[:49])
        return dict(message=entry['description'], mac=snapshot())


def executable(name):
    for directory in TOOLS:
        path = os.path.join(directory, name)
        if os.access(path, os.X_OK) and os.path.isfile(path):
            return path
    return None


def endpoint(value):
    host, sep, port = value.partition(':')
    require(sep and re.fullmatch('[1-9][0-9]{0,4}', port) and 1024 <= int(port) <= 65535 and port != '5555',
            '무선 디버깅 화면의 임시 포트가 필요합니다.')
    try:
        ip = ipaddress.IPv4Address(host)
    except ValueError:
        raise Denied('사설 IPv4 주소:포트를 입력하세요.')
    require(any(ip in ipaddress.ip_network(net) for net in ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')),
            '같은 사설망에서만 연결하세요.')
    return host


def network(host):
    route = run('/sbin/route', '-n', 'get', host)
    iface = re.search(r'interface:\s*(en\d+)\b', route)
    require(iface, '로컬 네트워크를 확인하세요.')
    addr = run('/usr/sbin/ipconfig', 'getifaddr', iface[1])
    mask = re.search(r'inet ' + re.escape(addr) + r' netmask (0x[0-9a-f]+)', run('/sbin/ifconfig', iface[1]))
    require(mask and (int(ipaddress.IPv4Address(addr)) ^ int(ipaddress.IPv4Address(host))) & int(mask[1], 16) == 0,
            '같은 사설망에 연결된 기기만 지원합니다.')
    router = run('/usr/sbin/ipconfig', 'getoption', iface[1], 'router', optional=True)
    router_mac = run('/usr/sbin/arp', '-n', router, optional=True) if router else None
    peer_mac = run('/usr/sbin/arp', '-n', host, optional=True)
    return digest([iface[1], addr, mask[1], router, router_mac, peer_mac])


def mdns_addresses(adb):
    # Use mDNS only to identify an alias of an existing ADB transport;
    # it never authorizes control or a new connection.
    listing = run(adb, 'mdns', 'services', optional=True) or ''
    addresses = {}
    for line in listing.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[1].rstrip('.') == '_adb-tls-connect._tcp':
            addresses.setdefault(parts[0] + '._adb-tls-connect._tcp', set()).add(parts[2])
    return {alias: next(iter(values)) for alias, values in addresses.items() if len(values) == 1}


def android(adb):
    rows = []
    listing = run(adb, 'devices', '-l')
    aliases = mdns_addresses(adb) if '._adb-tls-connect._tcp' in listing else {}
    for line in listing.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 2:
            continue
        serial, status = parts[:2]
        props = dict(item.split(':', 1) for item in parts[2:] if ':' in item)
        tid = props.get('transport_id', '')
        wifi = ':' in serial or '._adb-tls-' in serial
        route = 'Wi-Fi' if wifi else 'USB'
        ready = status == 'device' and tid.isdecimal() and not serial.startswith(('emulator-', '-'))
        address = aliases.get(serial.rstrip('.'), serial)
        net = ''
        if ready and wifi:
            try:
                net = network(endpoint(address))
            except Denied:
                ready = False
        identity = run(adb, '-t', tid, 'shell', 'getprop', 'ro.serialno', optional=True) if ready else None
        trusted = bool(identity and identity.isprintable() and identity.strip() == identity and
                       identity.lower() not in ('unknown', 'null', '0'))
        key = digest(['android', identity if trusted else (serial, tid)])
        if trusted and address != serial:
            reason = '자동 검색 · 연결 주소로 직접 연결 필요'
        elif trusted:
            reason = '연결됨'
        else:
            reason = {'unauthorized': '신뢰 필요', 'offline': '연결 끊김 · 다시 연결 필요'}.get(status, '지원 불가')
        rows.append(dict(id=digest([key, serial, tid, net]), device=key, platform='Android', route=route,
                         title=props.get('model', 'Android').replace('_', ' '), ready=trusted and address == serial,
                         status=reason, serial=serial, transport=tid))
    direct = {(row['device'], row['serial']) for row in rows if row['ready']}
    rows = [row for row in rows if (row['device'], aliases.get(row['serial'].rstrip('.'))) not in direct]
    for row in rows:
        row['disconnectable'] = False
        if row['route'] == 'Wi-Fi' and row['transport'].isdecimal() and ':' in row['serial']:
            try:
                endpoint(row['serial'])
                row['disconnectable'] = True
            except Denied:
                pass
    return distinct_routes(rows)


def distinct_routes(rows):
    # One identity can have two paths. Two connections claiming the same
    # identity on one path make even the other path ambiguous.
    seen, models, ids = set(), {}, set()
    ambiguous, repeated = set(), set()
    for row in rows:
        route = (row['device'], row['route'])
        if route in seen:
            ambiguous.add(row['device'])
        seen.add(route)
        if row['id'] in ids:
            repeated.add(row['id'])
        ids.add(row['id'])
        if row['platform'] == 'Android' and row['title'] != 'Android':
            if models.setdefault(row['device'], row['title']) != row['title']:
                ambiguous.add(row['device'])
    for index, row in enumerate(rows):
        if row['device'] in ambiguous:
            row.update(ready=False, status='동일 식별 정보 중복 · 다른 연결 해제 필요')
            if row['id'] in repeated:
                row['disconnectable'] = False
                row['id'] = digest([row['id'], index])
    return rows


def iphones():
    usb = []
    rows = []
    devices = run('/usr/sbin/ioreg', '-a', '-r', '-c', 'IOUSBHostDevice', '-d', '1', optional=True)
    if devices:
        for row in plistlib.loads(devices.encode()):
            if 'iPhone' in row.get('USB Product Name', ''):
                serial = row.get('USB Serial Number', '')
                usb.append(iphone_row(serial, 'USB', False, 'iPhone', row.get('locationID', len(usb))))
    if run('/usr/bin/xcrun', '--find', 'xcdevice', optional=True):
        output = run('/usr/bin/xcrun', 'xcdevice', 'list', '--timeout', '2', timeout=12, optional=True)
        if output:
            for item in json.loads(output):
                if item.get('simulator') or item.get('platform') != 'com.apple.platform.iphoneos' or 'iPhone' not in item.get('modelCode', ''):
                    continue
                route = {'usb': 'USB', 'wifi': 'Wi-Fi', 'network': 'Wi-Fi'}.get(item.get('interface'), '경로 미확인')
                phone = iphone_row(item.get('identifier', ''), route, item.get('available') is True,
                                   item.get('modelName', 'iPhone'), len(rows))
                rows.append(phone)
    known = {row['id'] for row in rows}
    for row in usb:
        if row['id'] in known:
            known.remove(row['id'])
        else:
            rows.append(row)
    return distinct_routes(rows)


def iphone_row(serial, route, available, title, location=None):
    serial = serial or ''
    identity = serial.replace('-', '').lower()
    valid = bool(re.fullmatch(r'[a-f0-9]+', identity))
    key = digest(['iphone', identity if valid else ['unidentified', route, location]])
    ready = valid and available and route in ('USB', 'Wi-Fi')
    status = '개발 연결됨' if ready else ('Finder 신뢰 확인 필요' if route == 'USB' else '개발 연결 확인 필요')
    return dict(id=digest([key, route]), device=key, platform='iPhone', route=route, title=title,
                ready=ready, status=status, serial=serial, disconnectable=False)


def mobile():
    adb = executable('adb')
    rows, warnings = [], []
    try:
        rows.extend(iphones())
    except (Denied, ValueError, plistlib.InvalidFileException):
        warnings.append('iPhone 목록 확인 제한 · Finder와 개발 도구를 확인하세요.')
    if adb:
        try:
            rows.extend(android(adb))
        except Denied:
            warnings.append('ADB 조회 실패 · 케이블과 Platform Tools를 확인하고 다시 조회하세요.')
    return dict(rows=[{k: v for k, v in row.items() if k not in ('serial', 'transport')} for row in rows],
                adb=bool(adb), scrcpy=bool(executable('scrcpy')), warnings=warnings)


def select(rows, req):
    matches = [x for x in rows if x['id'] == req['id'] and x['ready']]
    require(len(matches) == 1 and req.get('owner') is True, '승인·기기·연결 경로가 바뀌었습니다. 다시 선택하세요.')
    row = matches[0]
    require(row['route'] == 'USB' or req.get('network') is True, '신뢰한 네트워크에서만 사용하세요.')
    return row


def wireless(req, adb):
    value = req['address']
    require(req.get('network') is True and req.get('owner') is True, '신뢰한 기기와 네트워크를 확인하세요.')
    network(endpoint(value))
    if req['action'] == 'pair':
        require(re.fullmatch('[0-9]{6}', req['code']), '6자리 페어링 코드를 입력하세요.')
        result = run(adb, 'pair', value, data=req['code'] + '\n', timeout=25)
        require('Successfully paired' in result, '페어링 실패 · 주소와 코드를 다시 확인하세요.')
        return dict(message='페어링 승인됨 · 무선 디버깅의 연결 주소로 연결하세요.')
    require(value != req.get('pairAddress'), '페어링 주소가 아닌 연결 주소를 사용하세요.')
    result = run(adb, 'connect', value, timeout=15)
    require(result.strip().lower() in ('connected to ' + value, 'already connected to ' + value),
            '연결할 수 없습니다. 기기의 승인과 연결 포트를 확인하세요.')
    return dict(message='연결 요청 완료 · 목록에서 대상과 경로를 다시 선택하고 권한을 승인하세요.')


def bridge(adb, row, file):
    # Pin scrcpy's ADB calls to the approved transport. Reject drag/drop pushes and APK installs.
    file.write_text('''#!/bin/sh
set -eu
adb=%s
case "$1" in
  devices|start-server|version) exec "$adb" "$@" ;;
  -s) [ "$2" = %s ] || exit 1; shift 2 ;;
  *) exit 1 ;;
esac
case "$1" in
  push) [ "$#" = 3 ] && [ "$3" = /data/local/tmp/scrcpy-server.jar ] || exit 1 ;;
  forward|reverse|shell|get-state|get-serialno) ;;
  *) exit 1 ;;
esac
exec "$adb" -t %s "$@"
''' % (shlex.quote(adb), shlex.quote(row['serial']), shlex.quote(row['transport'])))
    file.chmod(0o700)


def session_args(req, scrcpy, row):
    label = f"MARU · {row['title']} · {row['device'][:6]} · {row['route']}"
    args = [scrcpy, '-s', row['serial'], '--no-audio', '--window-title=' + label]
    if not req.get('input'):
        args.append('--no-control')
    elif not req.get('clipboard'):
        # scrcpy manual paste shortcuts bypass --no-clipboard-autosync.
        args.append('--keyboard=disabled')
    if not (req.get('input') and req.get('clipboard') and req.get('sync')):
        args.append('--no-clipboard-autosync')
    if req.get('record'):
        file = Path(req['file'])
        require(file.is_absolute() and file.suffix == '.mp4' and not os.path.lexists(file), '새 MP4 파일을 선택하세요.')
        args.append('--record=' + str(file))
    return args


def check_transport(adb, row):
    # Do not poll unrelated phones or fall back to another transport.
    tid = row['transport']
    require(run(adb, '-t', tid, 'get-state', timeout=2) == 'device', '기기 신뢰 또는 연결이 해제되었습니다.')
    identity = run(adb, '-t', tid, 'shell', 'getprop', 'ro.serialno', timeout=2)
    net = network(endpoint(row['serial'])) if row['route'] == 'Wi-Fi' else ''
    require(digest([digest(['android', identity]), row['serial'], tid, net]) == row['id'],
            '기기 또는 네트워크가 변경되어 세션을 종료했습니다.')


def supervise(child, marker, app_pid, adb, row):
    # A stalled route/ADB lookup must not prevent the user from stopping input.
    finished = threading.Event()
    last_verified = time.monotonic()

    def monitor():
        nonlocal last_verified
        try:
            while not finished.wait(0.4):
                check_transport(adb, row)
                last_verified = time.monotonic()
        except Denied:
            return
        finally:
            finished.set()

    try:
        threading.Thread(target=monitor, daemon=True).start()
        while child.poll() is None:
            if marker.exists() or os.getppid() != app_pid:
                return dict(message='화면 세션을 종료했습니다.')
            require(not finished.wait(0.1) and time.monotonic() - last_verified < 6,
                    '연결·기기 신뢰·네트워크를 확인할 수 없어 세션을 종료했습니다. 다시 선택하고 승인하세요.')
        require(child.returncode == 0, '화면이 종료되었습니다. 기기 승인·제조사 입력 제한·scrcpy 버전을 확인하세요.')
        return dict(message='화면 세션이 끝났습니다.')
    finally:
        finished.set()
        if child.poll() is None:
            child.send_signal(signal.SIGINT)
            try:
                child.wait(timeout=3)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
                raise Denied('세션을 강제로 종료했습니다. 녹화 중이었다면 MP4 파일을 확인하세요.')


def watch(req, adb, row):
    scrcpy = executable('scrcpy')
    require(scrcpy, 'scrcpy 설치가 필요합니다.')
    token = req['token']
    require(re.fullmatch('[0-9A-Fa-f-]{36}', token), '세션 식별 오류')
    marker = ROOT / ('stop-' + token)
    with exclusive('input.lock'), tempfile.TemporaryDirectory() as tmp:
        wrapper = Path(tmp) / 'adb'
        bridge(adb, row, wrapper)
        try:
            check_transport(adb, row)
            require(not marker.exists() and os.getppid() == req['appPID'], '이미 종료된 세션입니다.')
            args = session_args(req, scrcpy, row)
            child = subprocess.Popen(args, env=dict(os.environ, ADB=str(wrapper)), stdin=subprocess.DEVNULL,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            reply = supervise(child, marker, req['appPID'], adb, row)
            if req.get('record'):
                file = Path(req['file'])
                require(file.is_file() and file.stat().st_size > 0, '녹화 파일을 확인할 수 없습니다. 저장 위치를 확인하세요.')
                reply['message'] += ' 선택한 위치에 녹화 파일이 있습니다. 재생을 확인하세요.'
            return reply
        finally:
            marker.unlink(missing_ok=True)


def phone_action(req):
    action = req['action']
    if action == 'stop':
        require(re.fullmatch('[0-9A-Fa-f-]{36}', req['token']), '세션 식별 오류')
        ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
        (ROOT / ('stop-' + req['token'])).touch(mode=0o600)
        return dict(message='종료 요청됨')
    if action == 'launch':
        target = select(iphones(), req)
        require(req.get('developer') and re.fullmatch(r'[a-zA-Z][a-zA-Z0-9_-]*(?:\.[a-zA-Z0-9_-]+)+', req['bundle']), '소유한 개발 앱의 번들 ID를 확인하세요.')
        run('/usr/bin/xcrun', 'devicectl', 'device', 'process', 'launch', '--device', target['serial'], req['bundle'], timeout=45)
        return dict(message='승인한 개발 앱을 실행했습니다. 기기에서 결과를 확인하세요.')
    adb = executable('adb')
    require(adb, 'Android Platform Tools 설치가 필요합니다.')
    if action in ('pair', 'connect'):
        return wireless(req, adb)
    rows = android(adb)
    if action == 'disconnect':
        # Offline entries cannot authorize input but may still hold an ADB route.
        matches = [x for x in rows if x['id'] == req['id'] and x['disconnectable']]
        require(len(matches) == 1 and req.get('owner') is True and req.get('network') is True,
                '무선 연결 대상이 바뀌었습니다. 다시 조회하고 신뢰한 경로를 선택하세요.')
        address = matches[0]['serial']
        require(sum(x['serial'] == address for x in rows) == 1, '중복 무선 주소입니다. 기기에서 연결을 해제하세요.')
        run(adb, 'disconnect', address)
        require(not any(x['serial'] == address for x in android(adb)), '연결이 남아 있습니다. 기기에서 무선 디버깅을 끄세요.')
        return dict(message='선택한 무선 주소 연결 해제 · 자동 재연결을 막으려면 기기에서 페어링을 삭제하세요.')
    row = select(rows, req)
    cmd = [adb, '-t', row['transport']]
    if action == 'session':
        return watch(req, adb, row)
    if action == 'test':
        require(req.get('developer') and re.fullmatch(r'[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_]+)+/[a-zA-Z0-9_.]+', req['bundle']), '소유한 테스트 패키지/러너를 입력하세요.')
        result = run(*cmd, 'shell', 'am', 'instrument', '-w', req['bundle'], timeout=180)
        require(re.search(r'OK \(\d+ tests?\)', result), '시험 실패 또는 결과 확인 제한 · 기기의 개발 로그를 확인하세요.')
        return dict(message='Android 개발 앱 시험 통과')
    require(action in ('install', 'push'), '허용되지 않은 작업입니다.')
    file = Path(req['file'])
    require(file.is_absolute() and file.is_file() and not file.is_symlink(), '일반 파일 하나를 선택하세요.')
    if action == 'install':
        require(req.get('developer') and req.get('install') and file.suffix.lower() == '.apk', '소유한 APK 설치를 별도 승인하세요.')
        require('Success' in run(*cmd, 'install', str(file), timeout=180), '앱 설치 실패')
        return dict(message='선택한 APK 설치 완료')
    require(req.get('transfer') and file.suffix.lower() != '.apk', '일반 파일 전송을 별도 승인하세요.')
    run(*cmd, 'push', str(file), '/sdcard/Download/' + os.urandom(4).hex() + '-' + file.name, timeout=180)
    return dict(message='Download 폴더로 전송 완료')


def dispatch(req):
    action = req['action']
    if action == 'mac':
        return dict(mac=snapshot())
    if action == 'sharingScope':
        # No stat/ls on shared paths, remote mounts, TCP probes or authorization
        # dialogs during scheduled observation. Only opaque scope tokens leave here.
        return dict(scope=sharing_scope(shares(inspect_paths=False), services(managed())))
    if action == 'service':
        return service_detail(req['key'])
    if action == 'inspect':
        path = os.path.realpath(req['path'])
        info = acl(path)
        require(info and os.path.isdir(path), '폴더와 외장 볼륨의 연결을 확인하세요.')
        return dict(path=path, info=info)
    if action == 'resolve':
        valid_name('LocalHostName', req['value'])
        addresses = resolve(req['value'])
        return dict(message='Bonjour · ' + (', '.join(addresses) if addresses else '응답 없음 · 중복 없음이 보장되지는 않습니다.'))
    if action == 'probe':
        folder = shares().get(req['key'])
        require(folder and folder == req['prior'], '공유가 변경되었습니다.')
        results = []
        uids = set()
        for key in ('allow', 'deny'):
            name = req[key]
            require(re.fullmatch('[a-zA-Z_][a-zA-Z0-9_.-]{0,63}', name), '일반 시험 계정 이름을 확인하세요.')
            uid = run('/usr/bin/id', '-u', name, optional=True)
            require(uid and uid.isdecimal() and int(uid) >= 501 and uid not in uids, '서로 다른 일반 시험 계정을 지정하세요.')
            uids.add(uid)
        for key in ('allow', 'deny'):
            name = req[key]
            cmd = shlex.join(['/usr/bin/sudo', '-n', '-u', name, '/bin/sh', '-c',
                              'if [ -r "$1" ] && [ -x "$1" ]; then echo 0; else echo 1; fi', 'test', folder['path']])
            script = 'on run argv\nreturn do shell script (item 1 of argv) with administrator privileges\nend run'
            status = run('/usr/bin/osascript', '-e', script, cmd, timeout=180)
            require(status in ('0', '1'), '계정 확인 제한')
            results.append('읽기 가능' if status == '0' else '읽기 불가')
        verdict = '기대와 일치' if results == ['읽기 가능', '읽기 불가'] else '기대와 다름 · ACL을 검토하세요'
        return dict(message=f'로컬 권한 {verdict} · 허용 계정: {results[0]} / 거부 계정: {results[1]} · 원격 SMB 인증은 별도 확인')
    if action in ('rename', 'folder', 'restore'):
        return change(req)
    if action == 'mobile':
        return dict(mobile=mobile())
    return phone_action(req)


def main():
    os.umask(0o077)
    try:
        req = json.loads(sys.stdin.buffer.read(262145))
        print(json.dumps(dispatch(req), ensure_ascii=False))
    except Denied as error:
        print(str(error), file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException):
        print('요청 또는 시스템 응답을 확인할 수 없습니다. 실제 상태를 다시 조회하세요.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
