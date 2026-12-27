"""Read-only local probe. Also runs over the app's existing pinned SSH transport."""
from contextlib import ExitStack
import ctypes
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import stat
import subprocess
from xml.parsers.expat import ExpatError


def identity():
    """Bind this observation to the platform and the observing account, not its alias."""
    # Darwin gethostuuid, as used by the peer identity store. No hardware serial or
    # account identifier leaves the probe, and an unavailable UUID has no substitute.
    host = (ctypes.c_ubyte * 16)()
    timeout = (ctypes.c_long * 2)(1, 0)
    try:
        if ctypes.CDLL(None).gethostuuid(host, timeout) or not any(host):
            return ''
    except (AttributeError, OSError):
        return ''
    return hashlib.sha256(b'maru.node.v1\0' + bytes(host) + str(os.getuid()).encode()).hexdigest()


_REPORT_FIELDS = {'version', 'observed', 'freeBytes', 'uptime', 'load', 'pressure',
                  'boot', 'status', 'scope', 'workload'}


def valid_report(value):
    if not isinstance(value, dict) or value.keys() != _REPORT_FIELDS:
        return False
    if any(type(value[key]) is not int or not 0 <= value[key] < 2**63
           for key in ('version', 'observed', 'freeBytes', 'uptime')):
        return False
    load, boot = value['load'], value['boot']
    return (value['version'] == 1 and value['observed'] > 0 and
            type(load) in (int, float) and 0 <= load < 2**63 and
            value['pressure'] in ('normal', 'warning', 'critical', 'unknown') and
            value['status'] in ('ok', 'warning') and value['scope'] == 'heartbeat' and
            value['workload'] == 'unknown' and isinstance(boot, str) and
            re.fullmatch(r'[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}', boot) is not None and
            boot != '00000000-0000-0000-0000-000000000000')


def boot_session():
    buf = ctypes.create_string_buffer(64)
    size = ctypes.c_size_t(len(buf))
    if ctypes.CDLL(None).sysctlbyname(b'kern.bootsessionuuid', buf, ctypes.byref(size), None, 0):
        return ''
    return buf.value.decode('ascii').lower()


def _report_fields(pairs):
    report = dict(pairs)
    if len(report) != len(pairs):
        raise ValueError()
    return report


def _heartbeat():
    # Anchor every lookup to a verified directory descriptor. Do not follow
    # aliases, wait on special files, or accept an old report after a reboot.
    try:
        with ExitStack() as opened:
            parent = None
            uid = 0
            for name in ('/Library', 'Application Support', 'MARU WorkBench Node', 'state'):
                if name == 'state':
                    uid = pwd.getpwnam('_marunode').pw_uid
                    if uid <= 0:
                        return None
                parent = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
                opened.callback(os.close, parent)
                info = os.fstat(parent)
                if info.st_uid != uid or stat.S_IMODE(info.st_mode) != 0o755:
                    return None
            fd = os.open('report.json', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            opened.callback(os.close, fd)
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != uid or info.st_nlink != 1 or
                    stat.S_IMODE(info.st_mode) != 0o644 or not 0 < info.st_size <= 4096):
                return None
            raw = os.read(fd, 4097)
            if len(raw) != info.st_size:
                return None
        report = json.loads(raw, object_pairs_hook=_report_fields)
        if valid_report(report) and report['boot'].lower() == boot_session():
            return report
    except (OSError, KeyError, AttributeError, ValueError, RecursionError):
        pass
    return None


def observation_time(value):
    if not isinstance(value, str):
        return None
    try:
        stamp = datetime.datetime.fromisoformat(value[:-1] + '+00:00' if value.endswith('Z') else value)
    except ValueError:
        return None
    return stamp if stamp.tzinfo else None


def validated_observation(data):
    """Return the observation time only for a complete, well-typed snapshot."""
    if not isinstance(data, dict) or not isinstance(data.get('coverage'), str):
        return None
    stamp = observation_time(data.get('observed'))
    if stamp is None:
        return None
    for group in (data.get('rows'), data.get('assets', [])):
        if not isinstance(group, list) or any(
                not isinstance(row, dict) or type(row.get('warning')) is not bool or
                not all(isinstance(row.get(key), str) for key in ('id', 'title', 'status', 'detail'))
                for row in group):
            return None
    return stamp


def decode_snapshot(observed, raw):
    try:
        data = json.loads(raw)
    except (TypeError, ValueError, RecursionError):
        return None, None
    stamp = validated_observation(data)
    if stamp is None or data['observed'] != observed:
        return None, None
    return stamp, data


def command(*args):
    # A successful empty Lima listing is distinct from a failed probe.
    try:
        out = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=5,
                             env={**os.environ, 'LC_ALL':'C', 'TART_NO_AUTO_PRUNE':'1',
                                  'TART_NO_TELEMETRY':'1'})
        if out.returncode == 0:
            return out.stdout.decode('utf-8', 'replace')
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


_VM_LISTS = (
    ('Tart', 'tart', ('list', '--source', 'local', '--format', 'json')),
    ('Lima', 'limactl', ('list', '--json')),
    ('Parallels', 'prlctl', ('list', '-a', '-o', 'uuid,status,name', '-j')),
)
_VM_STATES = {'running':'실행 중', 'stopped':'중지', 'suspended':'일시 중단',
              'paused':'일시 정지', 'starting':'시작 중', 'stopping':'종료 중'}


def _vm_rows(provider, output):
    # Lima emits one object per line; Tart and Parallels emit arrays.
    if provider == 'Lima':
        records = (json.loads(line) for line in output.splitlines() if line.strip())
    else:
        records = json.loads(output)
        if not isinstance(records, list):
            raise ValueError()
    rows = {}
    for record in records:
        if not isinstance(record, dict):
            raise ValueError()
        data = {key.lower(): value for key, value in record.items()}
        if provider == 'Tart' and str(data.get('source', 'local')).lower() != 'local':
            continue
        name = data.get('name')
        key = data.get('uuid', name) if provider == 'Parallels' else name
        if not all(isinstance(s, str) and s.isprintable() and s.strip() and len(s) <= 255
                   for s in (name, key)):
            raise ValueError()
        state = data.get('status', data.get('state'))
        status = _VM_STATES.get(str(state).lower(), '확인 제한')
        identity = f'vm/{provider}/{key}'
        row = dict(id=identity, title=name, status=status, detail=f'VM · {provider}', warning=False)
        if identity in rows and rows[identity] != row:
            rows[identity]['status'] = '확인 제한'
        else:
            rows[identity] = row
    return rows.values()


def _inventory(rows, coverage):
    # Do not use user-selected remote contexts or execute anything from the working directory.
    search = '/opt/homebrew/bin:/usr/local/bin:/Applications/Parallels Desktop.app/Contents/MacOS'
    for provider, executable, args in _VM_LISTS:
        tool = shutil.which(executable, path=search)
        if not tool:
            coverage.append(f'{provider} 도구 없음')
            continue
        output = command(tool, *args)
        try:
            machines = _vm_rows(provider, output) if output is not None else None
        except (ValueError, RecursionError):
            machines = None
        if machines is None:
            coverage.append(f'{provider} 목록 확인 제한')
            continue
        rows.extend(machines)
        partial = any(row['status'] == '확인 제한' for row in machines)
        coverage.append(f'{provider} {len(machines)}대' + (' (상태 확인 제한)' if partial else ''))


def service(name, domain, output, triggers):
    # Only inspect top-level launchd fields, never arguments or environment.
    fields = {}
    for key, value in re.findall(r'^\t(state|last exit code|last terminating signal|runs) = ([^\r\n]+)\r?$', output or '', re.M):
        value = value.strip()
        if fields.setdefault(key, value) != value:
            fields[key] = '확인 제한'
    state = fields.get('state')
    last = fields.get('last exit code', '—')
    signal = fields.get('last terminating signal', '')
    result = 'unknown'
    if re.fullmatch(r'-?[0-9]{1,10}', last):
        result = 'error' if int(last) else 'zero'
    else:
        last = '—'
    if signal and re.fullmatch(r'(?:SIG[A-Z0-9]{1,16}(?: ?\([0-9]{1,3}\))?|[1-9][0-9]{0,2})', signal):
        last = signal
        result = 'error'
    runs = fields.get('runs', '')
    if not re.fullmatch(r'[0-9]{1,20}', runs):
        runs = '—'
    if state == 'running':
        status = '실행 중'
    elif not state or state == '확인 제한':
        status = '미적재·확인 제한'
    elif result == 'error':
        status = '직전 오류'
    else:
        status = '예약·대기' if triggers else '비실행'
    return dict(id=domain+'/'+name, title=name, status=status, warning=status == '직전 오류',
                lastResult=result, conditions=triggers.split(', ') if triggers else [],
                detail=f'{domain} · 직전 종료 {last} · {runs}회 · {triggers or "조건 미확인"}')


TRIGGERS = ('StartInterval', 'StartCalendarInterval', 'RunAtLoad', 'KeepAlive', 'Sockets', 'WatchPaths')


def _registration(node, source, uid, data, raw):
    # A system daemon may name a different principal. A LaunchAgent runs in
    # the inspected GUI session even if its registration lives in /Library.
    if source == 'daemon':
        principal = data.get('UserName', 'root')
        if not isinstance(principal, str) or not principal.strip() or not principal.isprintable():
            raise ValueError()
        account = 'system' if principal == 'root' else 'specified'
    else:
        principal, account = str(os.getuid()), 'session'
    owner = definition = ''
    if node:
        owner = hashlib.sha256(f'{node}\0{source}\0{uid}\0{principal}'.encode()).hexdigest()
        digest = hashlib.sha256(owner.encode())
        digest.update(raw)
        definition = digest.hexdigest()
    return dict(source=source, account=account, owner=owner, definition=definition)


def _read_registration(path):
    # Bind the owner to the same file as the definition, even during replacement.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 1048576:
            raise ValueError()
        raw = os.read(fd, info.st_size + 1)
        if len(raw) != info.st_size:
            raise ValueError()
        return info.st_uid, raw
    finally:
        os.close(fd)


def snapshot(*, registrations_only=False):
    now = datetime.datetime.now(datetime.timezone.utc).isoformat()
    node = identity()
    rows, issues, assets = [], [], []
    registrations = {}
    unreadable = {'system': 0, 'gui': 0}
    coverage = ['시스템 및 현재 계정의 등록 작업 · 별도 계정과 VM 내부는 미확인']
    roots = [(Path('/Library/LaunchDaemons'), 'system', 'daemon'),
             (Path('/Library/LaunchAgents'), 'gui', 'globalAgent'),
             (Path.home()/'Library/LaunchAgents', 'gui', 'userAgent')]
    for folder, domain, source in roots:
        try:
            paths = sorted(folder.iterdir())
        except FileNotFoundError:
            continue
        except OSError:
            unreadable[domain] += 1
            issues.append(domain+' 등록 목록 접근 제한')
            continue
        for path in paths:
            if path.suffix != '.plist':
                continue
            try:
                uid, raw = _read_registration(path)
                data = plistlib.loads(raw)
                name = data.get('Label')
                if not isinstance(name, str) or not re.fullmatch(r'[A-Za-z0-9_.+-]{1,200}', name):
                    raise ValueError()
                record = _registration(node, source, uid, data, raw)
            except (OSError, ValueError, AttributeError, ExpatError, plistlib.InvalidFileException):
                unreadable[domain] += 1
                issues.append(domain+' 등록 정보 확인 제한')
                continue
            if (domain, name) in registrations:
                issues.append(domain+' 중복 등록 · 조건 확인 제한')
                registrations[domain, name][0].append(record)
            else:
                trigger = ', '.join(key for key in TRIGGERS if data.get(key))
                registrations[domain, name] = ([record], trigger)
    for (domain, name), (records, trigger) in registrations.items():
        target = 'system' if domain=='system' else f'gui/{os.getuid()}'
        output = None if registrations_only else command('/bin/launchctl', 'print', target+'/'+name)
        row = service(name, domain, output, trigger if len(records) == 1 else '')
        row['registrations'] = records
        if row['status'] == '미적재·확인 제한':
            issues.append(domain+' 일부 작업 미적재·확인 제한')
        rows.append(row)
    if registrations_only:
        return dict(observed=now, rows=rows, coverage=coverage[0], nodeID=node, unreadable=unreadable)
    _inventory(rows, coverage)
    for name, args in [('macOS',['/usr/bin/sw_vers','-productVersion']),('FileVault',['/usr/bin/fdesetup','status']),
                       ('SIP',['/usr/bin/csrutil','status']),('Gatekeeper',['/usr/sbin/spctl','--status']),
                       ('방화벽',['/usr/libexec/ApplicationFirewall/socketfilterfw','--getglobalstate'])]:
        lines = (command(*args) or '').splitlines()
        status = lines[0][:150] if lines else '확인 제한'
        assets.append(dict(id=name,title=name,status=status,detail='시동 볼륨' if name=='FileVault' else '시스템',
                           warning=not lines or 'disabled' in status.lower() or ' is off' in status.lower()))
    for folder in (Path('/Applications'),Path.home()/'Applications'):
        for app in sorted(folder.glob('*.app')):
            file = app/'Contents/Info.plist'
            try:
                if file.is_symlink() or file.stat().st_size > 2097152:
                    continue
                info = plistlib.loads(file.read_bytes())
                version = info.get('CFBundleShortVersionString') or info.get('CFBundleVersion') or '미확인'
                assets.append(dict(id=str(len(assets)),title=app.stem,status=str(version)[:80],detail=str(info.get('CFBundleIdentifier',''))[:120],warning=False))
            except (OSError, ValueError, AttributeError, ExpatError, plistlib.InvalidFileException):
                issues.append('일부 앱 판본 확인 제한')
    return dict(observed=now, rows=rows, assets=assets, nodeID=node, unreadable=unreadable,
                heartbeat=_heartbeat(),
                coverage=' · '.join(coverage + sorted(set(issues))))


if __name__ == '__main__':
    print(json.dumps(snapshot(),ensure_ascii=False))
