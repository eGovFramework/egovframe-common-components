"""Evaluate one solve(input) in the bundled sandbox. Never send expected answers."""
import json
from pathlib import Path
import signal
import subprocess


HERE = Path(__file__).resolve().parent
CONTENTS = HERE.parent if HERE.name == 'Resources' else HERE.parents[1]/'MARU WorkBench.app/Contents'
HELPER = CONTENTS/'Helpers/MaruLabRunner'
TIMEOUT = '시간 제한 초과 · 무한 반복이나 재귀를 확인하세요.'
ERRORS = {
    71: '메모리 제한 초과 · 중간 자료 크기를 줄이세요.',
    72: 'SyntaxError · JavaScript 문법을 확인하세요.',
    73: '전역 solve(input) 함수가 없습니다.',
    74: '실행 오류 · 초기화 또는 solve(input) 호출 중 예외가 발생했습니다.',
    75: '반환 오류 · 동기 함수에서 유한한 숫자 등 JSON 값만 반환하세요.',
    76: '출력 제한 초과 · JSON을 128 KiB 이내로 반환하세요.',
    -signal.SIGALRM: TIMEOUT,
    -signal.SIGXCPU: TIMEOUT,
    -signal.SIGKILL: TIMEOUT,
}


def run(source: str, value) -> dict:
    if not isinstance(source, str) or len(source) > 65536:
        return {'error': 'JavaScript 소스는 65,536자 이내여야 합니다.'}
    data = json.dumps(value, allow_nan=False, separators=(',', ':'))
    if len(data) > 1024 * 1024:
        raise ValueError('테스트 입력이 1 MiB를 초과합니다.')
    request = (json.dumps(source) + '\n' + data + '\n').encode('ascii')
    try:
        result = subprocess.run([HELPER], input=request, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=3, cwd='/', env={})
    except subprocess.TimeoutExpired as exc:
        if exc.stdout:
            return {'error': TIMEOUT}
        raise ValueError('JavaScript 격리 실행기 시작 시간 초과') from exc
    except OSError as exc:
        raise ValueError('JavaScript 격리 실행기를 시작할 수 없습니다. 앱 설치를 확인하세요.') from exc

    # The runner marks readiness only after sandbox, limits and trusted setup.
    if not result.stdout.startswith(b'\n') or result.returncode == 70:
        raise ValueError('JavaScript 격리 환경을 준비할 수 없습니다. 샌드박스와 실행 제한을 확인하세요.')
    if result.returncode == 74:
        return {'error': ERRORS[74] + result.stdout[1:].decode('utf-8')}
    if result.returncode in ERRORS:
        return {'error': ERRORS[result.returncode]}
    if result.returncode < 0:
        return {'error': 'JavaScript 실행 중단 · 재귀 깊이나 메모리 사용량을 확인하세요.'}
    if result.returncode:
        raise ValueError('JavaScript 격리 실행기가 비정상 종료되었습니다.')
    try:
        return {'value': json.loads(result.stdout)}
    except RecursionError:
        return {'error': '반환한 JSON의 중첩이 너무 깊습니다.'}
