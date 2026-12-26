"""Validate the WorkBench task table without changing sprint state."""

import argparse
from graphlib import CycleError, TopologicalSorter
from pathlib import Path
import re


HEADER = ['ID', '선행', '슬롯', '구현·인계물', '인수 증거']


def parse_tasks(text):
    tasks = {}
    in_table = False
    separator = False
    for number, line in enumerate(text.splitlines(), 1):
        line = line.strip()
        if not line.startswith('|'):
            if in_table and line:
                raise ValueError(f'{number}행: 작업 표 형식 오류')
            in_table = False
            continue
        cells = [part.strip() for part in line[1:].removesuffix('|').split('|')]
        if cells == HEADER:
            if tasks or in_table:
                raise ValueError('배정표는 한 개만 사용하세요')
            in_table = separator = True
            continue
        if not in_table:
            continue
        if len(cells) != len(HEADER) or not all(cells):
            raise ValueError(f'{number}행: 작업 열이 누락되거나 추가됨')
        if separator:
            if not all(re.fullmatch(r':?-{3,}:?', cell) for cell in cells):
                raise ValueError(f'{number}행: 표 구분선 오류')
            separator = False
            continue
        key, before, slot, _, _ = cells
        if not re.fullmatch(r'[A-Z]+[0-9]+', key) or key in tasks:
            raise ValueError(f'{number}행: 잘못된 ID 또는 중복 ID: {key}')
        if not re.fullmatch('[1-8]', slot):
            raise ValueError(f'{key}: 슬롯은 1~8')
        deps = [] if before == '-' else [item.strip() for item in before.split(',')]
        if len(set(deps)) != len(deps) or not all(deps):
            raise ValueError(f'{key}: 중복 또는 빈 선행 ID')
        tasks[key] = deps
    if not tasks:
        raise ValueError('작업 표를 찾을 수 없습니다')
    return tasks


def check(tasks):
    dependencies = {dep for deps in tasks.values() for dep in deps}
    missing = dependencies - tasks.keys()
    if missing:
        raise ValueError('누락된 선행 작업: ' + ', '.join(sorted(missing)))
    try:
        TopologicalSorter(tasks).prepare()
    except CycleError as error:
        raise ValueError('순환 의존: ' + ' → '.join(error.args[1])) from error
    sinks = tasks.keys() - dependencies
    if len(sinks) != 1:
        raise ValueError('통합되지 않은 종료 지점: ' + ', '.join(sorted(sinks)))
    ready = [key for key, deps in tasks.items() if not deps]
    return f'{len(tasks)}개 작업 · 최초 후보 {len(ready)}개: {", ".join(ready)} · 최종 {sinks.pop()}'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('table', type=Path)
    args = parser.parse_args()
    try:
        print(check(parse_tasks(args.table.read_text(encoding='utf-8'))))
    except (OSError, ValueError) as error:
        parser.error(str(error))
