"""Read-only reconciliation of the last stored observation with the role catalog."""
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import time

import service_snapshot


_CATALOG = Path(__file__).with_name('node_catalog.json')
_DOMAINS = ('system', 'gui')
_SOURCES = {'daemon': ('system', '시스템 데몬'), 'globalAgent': ('gui', '공용 에이전트'),
            'userAgent': ('gui', '사용자 에이전트')}
_ACCOUNTS = {'system': '시스템 계정', 'specified': '지정 계정', 'session': '현재 로그인 계정'}
_PROCESS = {'실행 중': '프로세스 실행 중', '예약·대기': '프로세스 비실행 · 예약·대기',
            '비실행': '프로세스 비실행', '직전 오류': '프로세스 비실행 · 직전 오류',
            '미적재·확인 제한': '프로세스 미확인 · 적재 여부와 조회 권한 확인'}
_LAST = {'zero': '직전 종료 0', 'error': '직전 종료 오류', 'unknown': '직전 종료 미확인'}
_PAST_ERRORS = {
    'S14': '누락된 세대·갱신', 'S15': '감사 누락·지연', 'S16': '실패 시 접근 거부',
    'S17': '백업 세대·마운트·복원 사본', 'S18': '수집 허용 범위·실패 시점', 'S19': '동의·미처리 범위',
}


def _digest(value):
    return hashlib.sha256(value.encode('utf-8')).hexdigest()


def _reference(value):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value) is not None


def catalog(role):
    if role == 'local':
        return []
    if role not in ('home', 'brain'):
        raise ValueError('대조할 기기 역할을 선택하세요.')
    try:
        entries = json.loads(_CATALOG.read_text(encoding='utf-8'))
        if not isinstance(entries, list):
            raise ValueError()
        seen = set()
        for entry in entries:
            prefix = {'home': 'S', 'brain': 'I'}[entry['role']]
            if (not re.fullmatch(prefix + '[0-9]{2}', entry['id']) or entry['id'] in seen or
                    not _reference(entry['match']) or entry['domain'] not in (*_DOMAINS, 'unknown') or
                    not all(isinstance(entry[k], str) and entry[k].strip() for k in ('title', 'stream', 'direction'))):
                raise ValueError()
            seen.add(entry['id'])
        selected = [entry for entry in entries if entry['role'] == role]
        if not selected:
            raise ValueError()
        return selected
    except (OSError, KeyError, TypeError, ValueError, RecursionError):
        raise ValueError('서비스 전환 대장을 읽을 수 없습니다. 앱 설치 상태를 확인하세요.') from None


def _scope(domain, record):
    if not isinstance(record, dict) or not all(_reference(record.get(k)) for k in ('owner', 'definition')):
        return ''
    source, account = record.get('source'), record.get('account')
    if (not isinstance(source, str) or source not in _SOURCES or _SOURCES[source][0] != domain or
            account not in (('system', 'specified') if domain == 'system' else ('session',))):
        return ''
    return f'{_SOURCES[source][1]} · {_ACCOUNTS[account]} {record["owner"][:10]}'


def _evidence(row):
    status = row['status']
    if status not in _PROCESS or row['warning'] != (status == '직전 오류'):
        return '대조 보류', '프로세스 근거 불일치 · 상태 재확인 필요'
    parts = [_PROCESS[status]]
    last = row.get('lastResult')
    if status != '직전 오류':
        parts.append(_LAST[last] if isinstance(last, str) and last in _LAST else _LAST['unknown'])
    conditions = row.get('conditions')
    if isinstance(conditions, list):
        parts.extend(key for key in service_snapshot.TRIGGERS if key in conditions)
    if status == '예약·대기':
        parts.append('다음 실행과 처리 결과 확인')
    elif status == '직전 오류' or last == 'error':
        parts.append('마지막 성공과 미처리분 확인')
    return status, ' · '.join(parts)


def _index(rows):
    groups = defaultdict(list)
    folded = Counter()
    disputed = set()
    bindings = []
    malformed = 0
    for row in rows:
        domain, sep, name = row['id'].partition('/')
        if domain == 'vm' and sep:
            continue  # VM listings do not identify registrations inside a VM.
        records = row.get('registrations')
        bindings.append(_digest(json.dumps([row['id'], row['title'], records], sort_keys=True)))
        if (not sep or domain not in _DOMAINS or not name.strip() or not name.isprintable() or
                name != row['title']):
            malformed += 1
            disputed.update(_digest(label) for label in (name, row['title']) if label.isprintable())
            continue
        folded[domain, name.casefold()] += 1
        groups[domain, _digest(name)].append(row)
    return groups, folded, disputed, sorted(bindings), malformed


def inventory(role, data):
    entries = catalog(role)
    stamp = service_snapshot.validated_observation(data)
    rows = []
    notes = ['저장된 서비스 상태']
    if stamp is None:
        data = {}
        notes.append('관측 없음 · 승인된 계정으로 상태를 확인하세요')
    else:
        notes.append(stamp.isoformat(timespec='seconds'))
    node = data.get('nodeID') if _reference(data.get('nodeID')) else ''
    age = time.time() - stamp.timestamp() if stamp else None
    fresh = bool(node and 0 <= age < 900)
    if stamp and not node:
        notes.append('기기·계정 신원 미확인 · 다시 관측하세요')
    if stamp and age < 0:
        notes.append('미래 시각 · 기기 시간을 확인하세요')
    elif stamp and age >= 900:
        notes.append('오래된 결과 · 상태를 다시 확인하세요')

    groups, folded, disputed, bindings, malformed = _index(data.get('rows', ()))
    gaps = data.get('unreadable')
    if not isinstance(gaps, dict) or any(type(gaps.get(d)) is not int or gaps[d] < 0 for d in _DOMAINS):
        gaps = None
        if stamp:
            notes.append('등록 목록 조회 범위 미확인 · 다시 관측하세요')
    else:
        notes.extend(f'{d} 등록 접근·판독 제한 {gaps[d]}건 · 권한과 등록 원본 확인' for d in _DOMAINS if gaps[d])
    if malformed:
        notes.append(f'등록 식별자·출처 불일치 {malformed}건 · 원본 확인')
    notes.append('시스템·현재 계정 범위 · 다른 계정·VM 내부·외부 의존성 미확인')

    expected = Counter((entry['domain'], entry['match']) for entry in entries)
    seen_labels = {label for _, label in groups}
    planned_labels = {label for _, label in expected}
    revision = ''
    if node:
        plan = sorted((e['id'], e['domain'], e['match']) for e in entries)
        revision = _digest(json.dumps([node, role, plan, bindings, gaps], sort_keys=True))

    def reconcile(key):
        domain, label = key
        observed = groups.get(key)
        if not stamp:
            return '미관측', '첫 관측 필요'
        if label in disputed:
            return '대조 보류', '등록 식별자·이름 불일치 · 현장 확인 필요'
        if domain == 'unknown':
            return '대조 보류', '기존 등록 도메인 미확인 · 소유자 확인 필요'
        if expected[key] > 1:
            return '중복', '대장 복수 대응 · 소유자 확인 필요'
        if not observed:
            if label in seen_labels:
                return '대조 보류', '등록 도메인 불일치 · 이전 근거 확인 필요'
            if not node or gaps is None or gaps[domain] or malformed:
                return '대조 보류', '등록 누락 판정 불가 · 조회 범위와 신원 확인 필요'
            return '누락 후보', '등록 미발견 · 이전·폐기 근거 확인 필요'
        row = observed[0]
        records = row.get('registrations')
        if (folded[domain, row['title'].casefold()] > 1 or
                isinstance(records, list) and len(records) > 1):
            return '중복', '중복 등록 또는 대소문자 충돌 · 소유자 확인 필요'
        scope = _scope(domain, records[0]) if isinstance(records, list) and records else ''
        status, evidence = _evidence(row)
        if not node or not scope or gaps is None:
            return '대조 보류', '신원·등록 출처·실행 주체 확인 필요 · ' + evidence
        if key not in expected and label in planned_labels:
            return '대조 보류', '대장과 등록 도메인 대조 필요 · ' + scope + ' · ' + evidence
        if key not in expected and role != 'local':
            status = '신규'
        return status, scope + ' · ' + evidence

    def append(identifier, title, key, context):
        status, detail = reconcile(key)
        warning = not fresh or status not in ('실행 중', '예약·대기', '비실행')
        if identifier in _PAST_ERRORS:
            context += f' · 과거 오류: {_PAST_ERRORS[identifier]} 확인 전 인계 금지'
            warning = True
        domain = key[0] if key[0] != 'unknown' else '도메인 미확인'
        binding = ''
        if key in expected and status in ('실행 중','예약·대기','비실행','직전 오류','미적재·확인 제한'):
            binding = _digest(json.dumps([key, groups[key][0]['registrations']], sort_keys=True))
        rows.append(dict(id=identifier, title=title, status=status, warning=warning, binding=binding,
                         detail=f'{context} · {domain} · {detail} · 기능 응답·업무 성공 미확인'))

    for entry in entries:
        append(entry['id'], f'{entry["id"]} · {entry["title"]}', (entry['domain'], entry['match']),
               ' · '.join(filter(None, (entry['stream'], entry['direction'], entry.get('goal')))))
    for key in groups:
        if key not in expected:
            ref = _digest('/'.join((node, role, *key)))
            append('registration.' + ref, f'등록 작업 {ref[:10]}', key, '담당·방향 확인 필요')
    rows.sort(key=lambda row: not row['warning'])
    return dict(rows=rows, message=' · '.join(notes), fresh=fresh, nodeID=node, revision=revision)
