"""One private test slot. No host, packet filter or remote service is modified."""
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import operations_feed as feed

SLOT = 'isolated.access.policy'
BASE = dict(deny='', permit='', countries='', blocked='', defaultDeny=False, until=0)
TARGET = ('device', 'service', 'path', 'owner', 'reason')


def load(db):
    raw = feed.setting(db, SLOT)
    return json.loads(raw) if raw else dict(active=BASE, accepted=BASE, previous=None,
                                           revision='initial', deadline=0, status='초기 정책')


def save(db, state, status):
    state.update(revision=uuid.uuid4().hex, status=status)
    feed.put(db, SLOT, json.dumps(state))


def decide(policy, request):
    return feed.decide(dict(policy, address=request.get('address'), country=request.get('country', '')))


def candidate(request):
    policy = {key: request.get(key) for key in (*BASE, *TARGET)}
    decide(policy, request)
    if (not all(isinstance(policy[key], str) and policy[key].strip() for key in TARGET)
            or (policy['permit'].strip() and policy['until'] <= time.time())):
        raise ValueError('대상·담당자·사유와 예외 만료 시각을 확인하세요.')
    return policy


def arm(revision):
    worker = subprocess.Popen([sys.executable, '-I', '-B', str(Path(__file__).resolve()), '_watch', revision],
                              start_new_session=True, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    with worker.stdout as pipe:
        if pipe.readline() != b'ready\n':
            worker.wait()
            raise RuntimeError('독립 복원 타이머를 시작할 수 없어 배포하지 않았습니다.')


def expire(db, state):
    if state['deadline'] and time.time() >= state['deadline']:
        state.update(active=state['accepted'], deadline=0)
        save(db, state, '관리 연결 미확인 · 자동 복원')
        db.commit()
        feed.record('policy', 'timeout', '격리 접근 정책 · 관리 연결 미확인으로 자동 복원했습니다.')
        return True
    return False


def watch(revision):
    # Open the existing store before acknowledging, without running schema writes
    # while the deploying client holds BEGIN IMMEDIATE.
    uri = (feed.ROOT / 'history.sqlite').as_uri() + '?mode=rw'
    with sqlite3.connect(uri, uri=True) as db:
        print('ready', flush=True)
        db.execute('BEGIN IMMEDIATE')
        state = load(db)
        db.commit()
        while state['revision'] == revision and state['deadline']:
            remaining = state['deadline'] - time.time()
            if remaining <= 0:
                db.execute('BEGIN IMMEDIATE')
                state = load(db)
                if state['revision'] == revision:
                    expire(db, state)
                return
            time.sleep(min(1, remaining))
            state = load(db)


def dispatch(action, request):
    if not isinstance(request, dict):
        raise ValueError('격리 정책 요청 형식을 확인하세요.')
    decision = ''
    with feed.database() as db:
        db.execute('BEGIN IMMEDIATE')
        state = load(db)
        expire(db, state)
        if action != 'status' and request.get('revision') != state['revision']:
            raise ValueError('격리 정책이 변경되었거나 기한이 지났습니다. 상태를 새로고침하세요.')
        if action == 'deploy':
            seconds = request.get('seconds', 60)
            if (state['deadline'] or request.get('approved') is not True
                    or type(seconds) is not int or not 1 <= seconds <= 300):
                raise ValueError('진행 중인 배포와 승인·복원 기한을 확인하세요.')
            state.update(active=candidate(request), deadline=time.time() + seconds)
            save(db, state, '격리 배포 · 관리 연결 확인 대기')
            arm(state['revision'])
        elif action == 'evaluate':
            decision = decide(state['active'], request)
        elif action == 'confirm':
            if (not state['deadline'] or request.get('confirmed') is not True
                    or not decide(state['active'], request).startswith('허용 ·') or expire(db, state)):
                raise ValueError('기한 내 허용된 관리 연결만 확정할 수 있습니다.')
            state.update(previous=state['accepted'], accepted=state['active'], deadline=0)
            save(db, state, '관리 연결 확인 · 확정')
        elif action == 'restore':
            if state['deadline']:
                state.update(active=state['accepted'], deadline=0)
            elif state['previous'] is not None:
                state.update(active=state['previous'], accepted=state['previous'], previous=None)
            else:
                raise ValueError('복원할 이전 정책이 없습니다.')
            save(db, state, '수동 복원')
        elif action != 'status':
            raise ValueError('지원하지 않는 격리 정책 작업입니다.')
        policy = state['active']
        return dict(revision=state['revision'], status=state['status'], deadline=state['deadline'],
                    canRestore=bool(state['deadline'] or state['previous'] is not None), decision=decision,
                    target=' · '.join(policy[key] for key in TARGET) if 'device' in policy else '기본 허용 · 사설·예약 주소 별도 검토')


if __name__ == '__main__':
    try:
        if sys.argv[1] == '_watch':
            watch(sys.argv[2])
        else:
            print(json.dumps(dispatch(sys.argv[1], json.load(sys.stdin)), ensure_ascii=False))
    except (OSError, sqlite3.Error, subprocess.SubprocessError, IndexError, KeyError, TypeError, RuntimeError, ValueError) as error:
        if sys.argv[1:2] == ['_watch'] or (sys.argv[1:2] in (['restore'], ['deploy']) and not isinstance(error, ValueError)):
            feed.record('policy', 'failure', '격리 접근 정책 작업 실패 · 현재 정책과 복원 상태를 확인하세요.')
        if isinstance(error, (ValueError, RuntimeError)) and str(error) and not str(error)[0].isascii():
            sys.exit(str(error))
        sys.exit('격리 정책 입력과 저장소 권한을 확인하세요.')
