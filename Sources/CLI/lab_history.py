"""Local benchmark metrics only. Do not persist prompts, excerpts, test data or answers here."""
from datetime import datetime
import json
from statistics import median

import runtime
from workbench import require

LIMIT = 100
UNKNOWN = '미확인'


def trial(model, tokens, ms):
    return dict(tokens=tokens, ms=round(ms), first=model.usage.get('first'),
                output=model.usage.get('output'), cost=model.usage.get('cost'))


def summarize(model, trials, passed, total, retries, elapsed):
    def summed(key):
        values = [t.get(key) for t in trials]
        return None if None in values else sum(values)

    first = [t.get('first') for t in trials]
    duration = summed('ms')
    output = summed('output')
    return dict(model=model, calls=len(trials), latency=median(t['ms'] for t in trials),
                first=median(first) if None not in first else None,
                rate=output*1000/duration if duration and output else None,
                elapsed=elapsed, tokens=summed('tokens'), output=output, cost=summed('cost'),
                passed=passed, total=total, retries=retries)


def comparison(report):
    results = []
    for name, row in report['rows'].items():
        scores = list(row['scores'].values())
        trials = [stage for score in scores for stage in score.values()]
        final = sum(s.get('retry', s['guided'])['ok'] for s in scores)
        results.append(summarize(name, trials, final, len(scores), sum('retry' in s for s in scores), row.get('elapsed')))
    return results


def coding(report):
    results = []
    for name in dict.fromkeys(step['model'] for step in report['steps']):
        steps = [step for step in report['steps'] if step['model'] == name]
        failed = steps[-1]['failed']
        passed = failed - 1 if failed else report['total']
        elapsed = sum(step['elapsed'] for step in steps) if all('elapsed' in s for s in steps) else None
        trials = [step if 'ms' in step else dict(step, ms=round(step['seconds'] * 1000)) for step in steps]
        results.append(summarize(name, trials, passed, report['total'], len(steps)-1, elapsed))
    return results


def read(directory):
    path = directory/'history.json'
    require(directory.resolve() == directory and not path.is_symlink(), '측정 이력 경로를 확인하세요.')
    if not path.exists():
        return []
    require(path.is_file() and path.stat().st_size <= 4*1024*1024, '측정 이력 파일을 확인하세요.')
    records = json.loads(path.read_text())
    require(isinstance(records, list) and all(isinstance(r, dict) for r in records), '측정 이력 형식을 확인하세요.')
    return records


def record(directory, kind, results, run):
    # Studio holds the lab session lock across the read/modify/write cycle.
    records = [item for item in read(directory) if item['run'] != run]
    records.insert(0, dict(run=run, at=datetime.now().isoformat(timespec='seconds'), kind=kind, results=results))
    runtime.write(directory/'history.json', json.dumps(records[:LIMIT], ensure_ascii=False, allow_nan=False))


def describe(result):
    def value(key, spec='', unit=''):
        number = result.get(key)
        return format(number, spec)+unit if number is not None else UNKNOWN

    passed = UNKNOWN if result['passed'] is None else f"{result['passed']}/{result['total']}"
    return (f"{result['model']} · 요청 {result['calls']}회 · 통과 {passed} · 재시도 {result['retries']}회\n"
            f"첫 텍스트 중앙값 {value('first', ',.1f', ' ms')} · 응답 완료 중앙값 {value('latency', ',.1f', ' ms')}\n"
            f"총 시간 {value('elapsed', ',.3f', '초')} · 요청 기준 처리량 {value('rate', ',.2f', ' 토큰/초')}\n"
            f"입력 토큰 {value('tokens', ',')} · 출력 토큰 {value('output', ',')} · 비용 {value('cost', '.8g', ' USD')}")


def panel(page):
    import lab
    import lab_repair
    records = read(lab.REPORT.parent)
    # Include still-available results generated before history tracking was installed.
    for path, kind, convert in [(lab.REPORT, '풀이 비교', comparison), (lab_repair.REPORT, '코딩 테스트', coding)]:
        raw = runtime.read(path)
        if raw:
            try:
                report = json.loads(raw)
                if 'run' not in report:
                    records.append(dict(at=report['at'], kind=kind, results=convert(report)))
            except (KeyError, TypeError, ValueError, AttributeError, IndexError):
                page.row('이전 결과 확인 필요', kind+' · 저장 형식을 읽을 수 없습니다.')
    page.row('측정 기준', '응답 지연은 OMP 요청부터 응답 완료까지의 중앙값입니다. 총 시간은 모델별 요청과 검증을 포함합니다. 입력은 캐시 포함, 비용은 OMP가 보고한 추정치로 청구액과 다를 수 있습니다.\n풀이 비교는 마지막 근거 풀이, 코딩 테스트는 모델별 마지막 제출의 통과 수입니다. 내 문제는 채점하지 않습니다. 재시도는 같은 모델에 다시 요청한 횟수입니다.')
    if not records:
        page.row('측정 이력 없음', '내 문제, 풀이 비교 또는 코딩 테스트를 실행하면 이 Mac에 최근 100건의 지표를 보관합니다.')
    for item in sorted(records, key=lambda r: r['at'], reverse=True)[:LIMIT]:
        page.row(item['at'].replace('T',' ')+' · '+item['kind'], '\n\n'.join(map(describe, item['results'])))
