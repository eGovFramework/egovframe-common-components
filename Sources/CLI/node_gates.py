"""Local review journal. Only the node ledger may consume or finish a pilot."""
from datetime import datetime, timezone
import json
import re
import time


_DAY = 86400
_PILOTS = {'home': 'S48', 'brain': 'I13'}
_STAGE = {'start': 'G0 관찰 중', 'g0': 'G0 재조사 통과', 'g1': 'G1 격리 복원 통과 · 읽기 비교 중',
          'g2': 'G2 읽기 비교 통과', 'g3': 'G3 시범 심사', 'g4': 'G4 인수 근거 기록'}
_RESULT = {'pending': '결과 미확인 · 원래 영수증만 대조하세요', 'failed': '시범 실패 · 양쪽 동결 후 대조하세요',
           'success': '이 Mac의 측정 영수증 1건 완료 · 업무 결과는 별도 확인'}

# The same field definitions drive the operator form, validation and audit display.
_OWNER = ('owner', 'ref', '현재 담당자 참조')
_APPROVER = ('approver', 'ref', '승인자 참조')
_REVIEWER = ('reviewer', 'ref', '독립 검토자 참조')
_PROOF = ('proof', 'ref', '시험 ID·범위·결과가 있는 현장 증거 참조')
_NEXT = ('nextReview', 'future', '다음 검증 시각')
_BACKUP = ('backupID', 'backup', '실제 격리 복원 사본')
_DRIFT = ('drift', 'ref', '판본 변경분·의존성 영향 없음 재검토 근거')
_FORMS = {
    'note': ('미확인·장애 기록', '대조 불가 항목도 현장 담당자에게 배정합니다. 진행 중인 심사는 중단됩니다.', [
        _OWNER, ('issue', 'issue', '보류 사유'), ('impact', 'ref', '영향·마지막 성공·누락 및 미처리 범위 참조'),
        ('lastSuccess', 'optionalPast', '마지막 업무 성공 시각'), ('missing', 'optionalCount', '누락·미처리 건수'),
        ('dependencies', 'ref', '외부 의존성·미확인 목록 참조'), _PROOF, _NEXT]),
    'start': ('G0 관찰 시작', '7일 관찰은 이 기록부터 계산합니다. 현장 자료는 참조 번호만 기록하세요.', [
        _OWNER, ('targetOwner', 'ref', '목표 담당자 참조'), _APPROVER,
        ('source', 'ref', '원본 보관처·대응 및 실제 기동 조건 참조'),
        ('dependencies', 'ref', '다른 계정·VM·저장소·외부 호출자 및 쓰기 대상 조사 참조'),
        ('direction', 'direction', '처리 방향'), ('reason', 'ref', '처리 이유·영향·중단 기준 참조'),
        ('rpo', 'minutes', '합의한 최대 데이터 손실 간격 RPO(분)'),
        ('rto', 'minutes', '합의한 최대 복구 시간 RTO(분)'), _NEXT,
        ('resolved', 'check', '이전 미확인·오류의 원인과 영향 범위를 대조하고 관찰 범위를 확정함')]),
    'g0': ('G0 재조사 판정', '업무 성공은 프로세스 실행이나 직전 종료 0으로 대신할 수 없습니다.', [
        ('lastSuccess', 'past', '마지막 업무 성공 시각'), ('missing', 'zero', '누락·미처리 건수'),
        ('unknown', 'zero', '미확인 필수 의존성·결과 불명 건수'), _PROOF, _APPROVER, _NEXT,
        ('catalog', 'check', '과거 78건의 대응 상태와 조사 밖 필수 업무를 현장 대장에서 확인함'),
        ('observation', 'check', '7일 관찰과 월간 등 장주기 정의·예약·권한·외부 소비자 검토를 마침')]),
    'g1': ('G1 격리 복원 판정', '사본 목록은 파일 무결성 검사 결과입니다. 실제 서비스 복원과 접근 권한은 독립 검토자가 판정하세요.', [
        _BACKUP, ('loss', 'minutes', '기준 시점부터 마지막 일관 시점까지 실측 RPO(분)'),
        ('recovery', 'minutes', '중단부터 재개 검증까지 실측 RTO(분)'), _PROOF, _REVIEWER, _NEXT,
        ('scope', 'check', '이 대상·담당·버전의 독립 매체 사본이며 빈 환경에서 운영망·예약·발송을 차단함'),
        ('function', 'check', '단독·동시 유실 시 필수 목록·권한·업무 결과를 대조하고 원본 보존을 확인함'),
        ('readonly', 'check', '기존 담당만 운영하고 신규는 승인된 읽기와 비식별 재생만 시작함')]),
    'replay': ('장주기 격리 재생 기록', '실제 주기 검증을 대신하지 않으며 G2를 통과하지 않습니다.', [
        _PROOF, _REVIEWER, ('isolated', 'check', '비식별 자료만 격리 재생하고 운영 효과가 없음을 확인함')]),
    'g2': ('G2 읽기 비교 판정', 'G1 이후 최소 72시간 및 실제 주기 2회가 필요합니다.', [
        ('cycles', 'cycles', '대조한 실제 주기 수'), ('differences', 'zero', '중요 차이·누락·결과 불명 건수'),
        ('effects', 'zero', '추가 과금·운영 쓰기·외부 전송 건수'), _PROOF, _REVIEWER, _NEXT,
        ('matched', 'check', '기존 담당만 운영했고 동일 기준점의 판본·권한·실제 결과·처리 건수를 대조함')]),
    'g3': ('G3 한 건 시범 심사', '5분 이내 별도 실행 승인이 필요합니다. 이 Mac에서 상태를 읽어 원장에 한 번 기록하며 운영 서비스에는 쓰지 않습니다.', [
        ('drain', 'ref', '기존 접수·예약 정지 및 진행분 대조 근거'), ('unknown', 'zero', '미종결·결과 불명 건수'),
        ('fence', 'ref', '이전 세대 거부 또는 기존 쓰기 경로 전부 차단 근거'),
        ('finalCopy', 'ref', '차단 후 최종 일관 사본·변경분 일치 근거'), _PROOF, _APPROVER, _NEXT,
        ('exclusive', 'check', '기존 권한·재부팅 경로까지 차단했거나 대상이 이전 세대를 거부하며 새 담당만 쓸 수 있음'),
        ('scope', 'check', '알림·외부 전송·과금이 분리된 상태 점검 한 건만 이 대상·기준점에서 재승인함')]),
    'g4': ('G4 인수 근거 기록', '이 기록은 서비스 변경·대상 확대·기존 기기 폐기 승인이 아닙니다.', [
        ('cycles', 'cycles', '시범 이후 실제 업무 주기 수'), ('differences', 'zero', '누락·중복·오경보·결과 불명 건수'),
        _BACKUP, _PROOF, _REVIEWER, _APPROVER, _NEXT,
        ('receipt', 'check', '측정 영수증과 실제 결과를 대조하고 재부팅·단절 뒤에도 한 담당만 처리함을 확인함'),
        ('restore', 'check', '시범 뒤 새 운영 세대의 독립 복원·권한·업무 결과를 검증함'),
        ('handoff', 'check', '7일 이상 관찰하고 실제 업무 주기·경보·반납 시험 및 운영자 인계를 마침')]),
    'review': ('검증 기한 갱신', '기한이 지난 근거를 현장에서 다시 검토하세요. 시범 승인은 자동 갱신되지 않습니다.', [
        _PROOF, _REVIEWER, _NEXT, ('current', 'check', '이전 증거·담당·범위와 현재 의존성에 차이가 없음을 확인함')]),
    'before': ('쓰기 전 복귀 확인', '신규 경로 차단 후 기존 담당만 재개합니다. 다음 심사는 G0부터 다시 시작합니다.', [
        _PROOF, _APPROVER, ('blocked', 'check', '신규 경로 차단·새 효과 없음 및 기존 단일 담당 복귀를 확인함')]),
    'after': ('쓰기 경계 이후 복귀 확인', '우선 신규 환경에서 정합성을 회복하세요. 원본 복원은 발송·비용·자격 변경을 취소하지 않습니다.', [
        ('preserved', 'ref', '양쪽 동결·차이·외부 영수증 보존 근거'),
        ('reverse', 'ref', '작업 번호별 변경분 역이관 및 대조 근거'),
        ('unknown', 'zero', '누락·중복·충돌·결과 불명 건수'), _PROOF, _REVIEWER, _APPROVER,
        ('blocked', 'check', '신규 경로를 차단하고 기존 단일 담당 복귀를 재승인함 · 시범 재사용 불가')]),
}
_CHOICES = {'issue': ['미확인 의존성', '권한 부족', '결과 불명', '실패·미처리', '대응 불일치'],
            'direction': ['인계', '연동', '보류']}
_TITLES = {key: form[0] for key, form in _FORMS.items()}
_TITLES.update(stop='신규 접수 중단', pending='시범 접수 · 재사용 금지', success='측정 영수증 완료', failed='시범 실패')


def _now():
    return int(time.time())


def _utc(stamp):
    return datetime.fromtimestamp(stamp, timezone.utc).strftime('%Y-%m-%d %H:%M UTC')


def _load(db, key):
    # A journal row contains the evidence once, plus a compact checkpoint of the
    # decision. Do not implicitly commit the caller's single-writer transaction.
    db.execute('''CREATE TABLE IF NOT EXISTS node_gate_events(
        seq INTEGER PRIMARY KEY, role TEXT NOT NULL, service TEXT NOT NULL, origin TEXT NOT NULL,
        stamp INTEGER NOT NULL, action TEXT NOT NULL, evidence TEXT NOT NULL, decision TEXT NOT NULL)''')
    db.execute('''CREATE INDEX IF NOT EXISTS node_gate_target ON node_gate_events(role,service,origin,seq)''')
    row = db.execute('''SELECT seq,stamp,decision FROM node_gate_events
                        WHERE role=? AND service=? AND origin=? ORDER BY seq DESC LIMIT 1''', key).fetchone()
    return (row[0], row[1], json.loads(row[2])) if row else (0, 0, {})


def _save(db, key, stamp, action, evidence, state):
    cursor = db.execute('''INSERT INTO node_gate_events(role,service,origin,stamp,action,evidence,decision)
                           VALUES(?,?,?,?,?,?,?)''', (*key, stamp, action, json.dumps(evidence), json.dumps(state)))
    return cursor.lastrowid


def _approved(state, stamp):
    return (state.get('stage') == 'g3' and not state.get('stopped')
            and 0 <= stamp - state['approvedAt'] < 300 and stamp < state['nextReview'])


def _ready(state, stamp):
    return _approved(state, stamp) and not state.get('operationID')


def pilot_ready(db, role, serviceID, nodeID, revision):
    if _PILOTS.get(role) != serviceID:
        return False
    _, _, state = _load(db, (role, serviceID, 'local'))
    return (_ready(state, _now()) and state['nodeID'] == nodeID and state['revision'] == revision)


def pilot_approval(db, role, serviceID):
    seq, _, state = _load(db, (role, serviceID, 'local'))
    return seq if _ready(state, _now()) else 0


def record_pilot(db, role, serviceID, operationID):
    key = role, serviceID, 'local'
    _, _, state = _load(db, key)
    stamp = _now()
    if (not isinstance(operationID, str) or not operationID or _PILOTS.get(role) != serviceID
            or not _ready(state, stamp)):
        raise ValueError('이 대상은 시범 승인이 없거나 만료·소진·중단되었습니다.')
    state.update(operationID=operationID, result='pending')
    _save(db, key, stamp, 'pending', {}, state)


def _pending(state, operationID):
    return state.get('result') == 'pending' and state['operationID'] == operationID


def pilot_active(db, role, serviceID, operationID):
    _, _, state = _load(db, (role, serviceID, 'local'))
    return _pending(state, operationID) and _approved(state, _now())


def finish_pilot(db, role, serviceID, operationID, success):
    key = role, serviceID, 'local'
    _, _, state = _load(db, key)
    stamp = _now()
    if type(success) is not bool or not _pending(state, operationID) or (success and not _approved(state, stamp)):
        raise ValueError('시범 접수와 종료 대상이 다르거나 승인이 만료·중단되었습니다. 원래 영수증을 대조하세요.')
    state.update(result='success' if success else 'failed', finishedAt=stamp)
    if not success:
        state['stopped'] = True
    _save(db, key, stamp, state['result'], {}, state)


def _restores(db, state, stamp):
    after = state.get('finishedAt', 0)
    return [dict(id=identity, verifiedAt=verified) for identity, verified in db.execute('''
        SELECT backupID,verifiedAt FROM node_restores WHERE rehearsal=0 AND verifiedAt>? AND verifiedAt<=?
        AND backupID<>? ORDER BY verifiedAt DESC,backupID LIMIT 20''', (after, stamp, state.get('backupID', '')))]


def _validate(fields, supplied, restores, stamp, state):
    if not isinstance(supplied, dict) or supplied.keys() != {field['id'] for field in fields}:
        raise ValueError('필수 근거와 재검토 항목을 모두 확인하세요.')
    data = {}
    for field in fields:
        name, kind, label = field['id'], field['kind'], field['label']
        value = supplied[name]
        if kind == 'check':
            valid = value is True
        elif kind == 'ref':
            valid = isinstance(value, str) and re.fullmatch(r'[A-Z]{1,6}-[0-9]{1,12}', value)
        elif kind in _CHOICES:
            valid = value in _CHOICES[kind]
        elif kind in ('optionalPast', 'optionalCount') and value == 'unknown':
            valid = True
        elif kind in ('future', 'past', 'optionalPast'):
            valid = type(value) is int and 0 < value <= 253402300799 and (value > stamp) == (kind == 'future')
        elif kind == 'backup':
            valid = any(item['id'] == value for item in restores)
        else:
            valid = type(value) is int and 0 <= value <= 2**31 - 1
            if kind == 'zero':
                valid = valid and value == 0
            elif kind == 'cycles':
                valid = valid and value >= 2
        if not valid:
            raise ValueError(f'{label} 항목을 확인하세요.')
        data[name] = value
    if 'reviewer' in data and data['reviewer'] in (state['owner'], state['targetOwner']):
        raise ValueError('현재·목표 담당자가 아닌 독립 검토자의 근거가 필요합니다.')
    if 'loss' in data and (data['loss'] > state['rpo'] or data['recovery'] > state['rto']):
        raise ValueError('합의한 RPO 또는 RTO를 초과했습니다. 사본과 절차를 보완하세요.')
    return data


def _next(key, state, row, inventory, stamp, previous):
    role, service, origin = key
    stage = state.get('stage')
    if state.get('returned'):
        return None, '쓰기 경계 이후 복귀를 기록했습니다. 시범은 재사용할 수 없습니다.'
    if state.get('result') == 'pending':
        return None, '양쪽을 동결하고 차이와 영수증을 보존하세요. 원래 요청 대조 전에는 복귀할 수 없습니다.'
    if not inventory.get('fresh') or not inventory.get('nodeID') or not inventory.get('revision'):
        return None, '최근 성공한 관측이 필요합니다. 대장에서 읽기 전용 조사를 다시 하세요.'
    if row.get('warning') is not False or not row.get('binding'):
        return None, '등록·실행 주체·오류가 미확인입니다. 담당자와 원본을 대조하세요.'
    if previous > stamp:
        return None, '원장보다 현재 시각이 이릅니다. 시계를 확인하세요.'
    if not stage:
        return 'start', ''
    if state['nodeID'] != inventory['nodeID']:
        return None, '기기 또는 조회 계정이 다릅니다. 기존 기기에서 심사와 미종결 작업을 확인하세요.'
    if state.get('stopped'):
        return ('after' if 'operationID' in state else 'before'), '신규 접수 중단 · 현장 복귀 조건을 확인하세요.'
    if state['binding'] != row['binding']:
        return None, '등록·실행 주체·정의가 바뀌었습니다. 심사를 중단하고 변경분을 대조하세요.'
    if stage == 'g4':
        return None, '시범 근거 기록 완료 · 운영 권한이나 예약은 변경하지 않았습니다.'
    if state['nextReview'] <= stamp:
        return 'review', '검증 기한이 지났습니다.'
    if stage == 'g0' and state['direction'] == '보류':
        return None, '보류 대상입니다. 기존 실행을 유지하고 미확인 범위를 해소하세요.'
    if stage in ('g2', 'g3') and (origin != 'local' or _PILOTS[role] != service or state['direction'] != '인계'):
        return None, '읽기 전용 한도입니다. 시범은 이 Mac에서 I13 또는 S48 인계 심사만 가능합니다.'
    if stage == 'g3' and not state.get('result'):
        if _ready(state, stamp) and state['revision'] == inventory['revision']:
            return None, '한 건 심사 유효 · 대장의 1회 점검에서 별도 승인하세요. 만료: ' + _utc(state['approvedAt'] + 300)
        return 'g3', '판본 또는 기한이 바뀌었습니다. 차단 근거와 대상을 재승인하세요.'
    due = {'start': 7, 'g1': 3, 'g3': 7}.get(stage, 0) * _DAY + state.get('finishedAt', state['since'])
    if stamp < due:
        return ('replay' if stage == 'g1' else None), '관찰 중 · 가장 이른 판정 시각: ' + _utc(due)
    return {'start': 'g0', 'g0': 'g1', 'g1': 'g2', 'g2': 'g3', 'g3': 'g4'}[stage], ''


def _form(action, drift, unresolved=False):
    title, hint, fields = _FORMS[action]
    if drift and action != 'note':
        fields = [*fields, _DRIFT]
    if unresolved and action in ('start', 'before'):
        fields = [*fields, ('resolution', 'ref', '기록한 미확인분의 원본·외부 영수증 대조 및 해소 근거')]
    return dict(id=action, title=title, hint=hint, fields=[
        dict(id=name, kind=kind, label=label, choices=_CHOICES.get(kind, [])) for name, kind, label in fields])


def _snapshot(db, key, inventory, state, seq, stamp, previous):
    row = next((item for item in inventory['rows'] if item['id'] == key[1]), {})
    action, message = _next(key, state, row, inventory, stamp, previous)
    restores = _restores(db, state, stamp) if action in ('g1', 'g4') else []
    if action in ('g1', 'g4') and not restores:
        message = '격리 복원에서 실제 사본을 먼저 검증하세요. 연습 사본은 제외하며 G4는 시범 후 다른 세대가 필요합니다.'
        action = None
    drift = state.get('stage') and state['revision'] != inventory['revision']
    forms = [_form(action, drift, state.get('unresolved'))] if action else []
    if action == 'g2':
        forms.append(_form('replay', drift))
    if not state.get('returned'):
        forms.append(_form('note', False))
    return dict(seq=seq, nodeID=inventory['nodeID'], revision=inventory['revision'],
                observed=inventory.get('observed', ''), source=inventory['message'],
                status=_STAGE.get(state.get('stage'), 'G0 재조사 대기'), message=message,
                match=row.get('status', '미확인'), forms=forms, restores=restores,
                canStop=bool(state.get('stage') and not state.get('stopped')),
                result=_RESULT.get(state.get('result'), ''), operationID=state.get('operationID', ''),
                owner=state.get('owner', ''), targetOwner=state.get('targetOwner', ''),
                nextReview=state.get('nextReview'), stopped=bool(state.get('stopped')))


def _history(db, key):
    entries = []
    for seq, stamp, action, evidence, decision in db.execute('''SELECT seq,stamp,action,evidence,decision
            FROM node_gate_events WHERE role=? AND service=? AND origin=? ORDER BY seq DESC''', key):
        data, state = json.loads(evidence), json.loads(decision)
        lines = []
        if action in _FORMS:
            for name, kind, label in [*_FORMS[action][2], _DRIFT, ('resolution', 'ref', '미확인분 해소 근거'),
                                      ('verifiedAt', 'past', '파일 복원 검증 시각')]:
                if name not in data:
                    continue
                value = data[name]
                if value == 'unknown':
                    value = '미확인'
                elif kind in ('future', 'past', 'optionalPast'):
                    value = _utc(value)
                lines.append(f'{label}: {value}' if kind != 'check' else '확인 · ' + label)
        observed = data if action == 'note' else state
        if observed.get('nodeID'):
            lines.extend(['기기 ' + observed['nodeID'], '판본 ' + observed['revision']])
        if state.get('operationID'):
            lines.append('요청 ' + state['operationID'])
        entries.append(dict(id=seq, title=_TITLES[action], stamp=stamp, detail='\n'.join(lines)))
    return entries


def _advance(state, action, data, inventory, service, stamp):
    if action == 'note':
        data.update(nodeID=inventory['nodeID'], revision=inventory['revision'])
        state['unresolved'] = True
        if state.get('stage'):
            state['stopped'] = True
        return
    if action == 'start':
        state.clear()
        state.update(nodeID=inventory['nodeID'], binding=next(r['binding'] for r in inventory['rows'] if r['id'] == service))
        state.update({name: data[name] for name in ('owner', 'targetOwner', 'direction', 'rpo', 'rto')})
    state['revision'] = inventory['revision']
    if action in _STAGE:
        state.update(stage=action, since=stamp)
    if 'nextReview' in data:
        state['nextReview'] = data['nextReview']
    if action == 'g1':
        state['backupID'] = data['backupID']
    elif action == 'g3':
        state['approvedAt'] = stamp
    elif action == 'review' and state['stage'] == 'g3':
        state['approvedAt'] = 0
    elif action == 'before':
        node, revision = state['nodeID'], state['revision']
        state.clear()
        state.update(nodeID=node, revision=revision)
    elif action == 'after':
        state['returned'] = True


def dispatch(db, action, r, inventory):
    key = r['role'], r['serviceID'], r['origin']
    if key[0] not in _PILOTS or key[2] not in ('local', 'remote') or not action.startswith('gate-'):
        raise ValueError('대상 기기·역할·심사 동작을 확인하세요.')
    action = action[5:]
    with db:
        db.execute('BEGIN' if action == 'show' else 'BEGIN IMMEDIATE')
        seq, previous, state = _load(db, key)
        stamp = _now()
        # Never depend on current inventory, timing or a stale UI version for a stop.
        if action == 'stop':
            if not state.get('stage'):
                return dict(message='중단할 심사가 없습니다.')
            if not state.get('stopped'):
                state['stopped'] = True
                _save(db, key, stamp, action, {}, state)
            return dict(message='신규 접수를 중단했습니다. 이미 접수된 요청은 영수증을 대조하세요.')
        inv = inventory() if callable(inventory) else inventory
        view = _snapshot(db, key, inv, state, seq, stamp, previous)
        if action != 'show':
            if (type(r.get('seq')) is not int or r.get('seq') != seq or r.get('nodeID') != inv['nodeID']
                    or r.get('revision') != inv['revision']):
                raise ValueError('대상·판본 또는 심사 기록이 바뀌었습니다. 새로고침 후 다시 확인하세요.')
            form = next((item for item in view['forms'] if item['id'] == action), None)
            if not form:
                raise ValueError('현재 허용되지 않는 심사입니다. ' + view['message'])
            data = _validate(form['fields'], r.get('evidence'), view['restores'], stamp, state)
            if 'backupID' in data:
                data['verifiedAt'] = next(item['verifiedAt'] for item in view['restores'] if item['id'] == data['backupID'])
            _advance(state, action, data, inv, key[1], stamp)
            seq = _save(db, key, stamp, action, data, state)
            view = _snapshot(db, key, inv, state, seq, stamp, stamp)
        view['history'] = _history(db, key)
        return view
