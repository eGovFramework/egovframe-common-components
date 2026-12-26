"""Standalone Hermes CLI adapter. Only schedule metadata crosses the SSH boundary."""
from datetime import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def require(ok, message):
    if not ok:
        raise ValueError(message)


def empty_profile(text):
    # 1.0.x does not expose structured listings. Never infer an empty queue from a table.
    return re.fullmatch(r"No scheduled jobs in profile '[^'\r\n]+'\.\nCreate one with '[^'\r\n]+' or the /cron command in chat\.", text.strip()) is not None


def hermes():
    binary = Path.home()/'.local/bin/hermes'
    require(binary.is_file() and os.access(binary, os.X_OK), '이 실행기에 Hermes CLI가 없습니다. 예약 사본으로 대조하세요.')
    def read(*args):
        result = subprocess.run([str(binary), *args], cwd=Path.home(), stdin=subprocess.DEVNULL, capture_output=True, timeout=8)
        require(result.returncode == 0 and len(result.stdout) <= 2**20, 'Hermes 읽기 권한 또는 판본을 확인하세요.')
        return result.stdout.decode()
    version = read('--version')
    require(re.search(r'\d+\.\d+',version), 'Hermes 판본 확인 필요')
    help_text = read('cron','list','--help')
    args = ['cron','list']
    if '--all' in help_text:
        args.append('--all')
    if '--json' not in help_text:
        require('--all' in args and empty_profile(read(*args)), 'Hermes JSON 미지원 또는 기존 예약 발견 · 수동 대조 필요')
        return []
    payload = json.loads(read(*args,'--json'))
    jobs = payload['jobs'] if isinstance(payload, dict) else payload
    require(isinstance(jobs, list), 'Hermes 예약 목록 형식 오류')
    rows = []
    for job in jobs:
        label = str(job.get('name', '')).casefold()
        kinds = [kind for kind, words in [('queue',('omp',)), ('benchmark',('benchmark','벤치마크')), ('briefing',('brief','브리핑'))] if any(word in label for word in words)]
        require(len(kinds)==1, '분류되지 않은 Hermes 예약이 있습니다. 수동 대조하세요.')
        enabled = job.get('enabled', job.get('active'))
        require(type(enabled) is bool, 'Hermes 실행 상태 확인 필요')
        stamp = job.get('last_run_at') or 0
        if isinstance(stamp, str):
            stamp = int(datetime.fromisoformat(stamp.replace('Z','+00:00')).timestamp())
        rows.append(dict(kind=kinds[0], id=job['id'], last=stamp, active=enabled))
    return rows


if __name__=='__main__':
    try:
        rows=hermes()
        print(json.dumps({'total':len(rows),'active':sum(row['active'] for row in rows)}))
    except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError):
        sys.exit(1)
