"""Read-only local probe. Also runs over the app's existing pinned SSH transport."""
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
from xml.parsers.expat import ExpatError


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
    failure = bool(re.fullmatch(r'-?[0-9]{1,10}', last) and int(last) != 0)
    if signal and re.fullmatch(r'(?:SIG[A-Z0-9]+(?: ?\([0-9]+\))?|[1-9][0-9]*)', signal):
        last = signal
        failure = True
    if state == 'running':
        status = '실행 중'
    elif not state or state == '확인 제한':
        status = '미적재·확인 제한'
    elif failure:
        status = '직전 오류'
    else:
        status = '예약·대기' if triggers else '비실행'
    return dict(id=domain+'/'+name, title=name, status=status, warning=status == '직전 오류',
                detail=f'{domain} · 직전 종료 {last} · {fields.get("runs", "—")}회 · {triggers or "조건 미확인"}')


def snapshot():
    now = datetime.datetime.now(datetime.timezone.utc).isoformat()
    rows, issues, assets = [], [], []
    registrations = {}
    coverage = ['시스템 및 현재 계정의 등록 작업 · 별도 계정과 VM 내부는 미확인']
    roots = [(Path('/Library/LaunchDaemons'),'system'),(Path('/Library/LaunchAgents'),'gui'),(Path.home()/'Library/LaunchAgents','gui')]
    for folder, domain in roots:
        try:
            paths = sorted(folder.iterdir())
        except FileNotFoundError:
            continue
        except OSError:
            issues.append(domain+' 등록 목록 접근 제한')
            continue
        for path in paths:
            if path.suffix != '.plist' or path.is_symlink():
                continue
            try:
                if not path.is_file() or path.stat().st_size > 1048576:
                    raise ValueError()
                data = plistlib.loads(path.read_bytes())
                name = data.get('Label', path.stem)
                trigger = ', '.join(key for key in ('StartInterval','StartCalendarInterval','RunAtLoad','KeepAlive','Sockets','WatchPaths') if data.get(key))
            except (OSError, ValueError, AttributeError, ExpatError, plistlib.InvalidFileException):
                issues.append(domain+' 등록 정보 확인 제한')
                continue
            if not isinstance(name,str) or not re.fullmatch(r'[A-Za-z0-9_.+-]{1,200}',name):
                issues.append('잘못된 서비스 레이블 제외')
                continue
            if (domain, name) in registrations:
                issues.append(domain+' 중복 등록 · 조건 확인 제한')
                trigger = ''
            registrations[domain, name] = trigger
    for (domain, name), trigger in registrations.items():
        target = 'system' if domain=='system' else f'gui/{os.getuid()}'
        row = service(name, domain, command('/bin/launchctl', 'print', target+'/'+name), trigger)
        if row['status'] == '미적재·확인 제한':
            issues.append(domain+' 일부 작업 미적재·확인 제한')
        rows.append(row)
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
    return dict(observed=now, rows=rows, assets=assets,
                coverage=' · '.join(coverage + sorted(set(issues))))


if __name__ == '__main__':
    print(json.dumps(snapshot(),ensure_ascii=False))
