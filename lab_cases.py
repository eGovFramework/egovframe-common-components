"""Local benchmark fixtures. Model replies are data, never commands or queries."""

import csv
import ipaddress
import itertools
import json
import re
import sqlite3
from contextlib import closing
from dataclasses import dataclass
from typing import Callable, Tuple


def _unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('중복 키')
    return obj


@dataclass(frozen=True)
class Case:
    title: str
    question: str
    _validate: Callable[[dict], Tuple[bool, str]]
    schema: str

    def check(self, answer):
        invalid = False, '지정된 키만 있는 JSON 객체 하나로 답하세요.'
        if not isinstance(answer, str) or len(answer) > 4096:
            return invalid
        try:
            data = json.loads(answer, object_pairs_hook=_unique_object)
        except (ValueError, RecursionError):
            return invalid
        return self._validate(data) if isinstance(data, dict) else invalid


_CSV = (
    (r"7| 'Kim|Lee'| 'it\'s ok'", ['7', 'Kim|Lee', "it's ok"]),
    (r"8|  ' A '| x\|y", ['8', ' A ', 'x|y']),
    (r"9|| 'a\\b'", ['9', '', 'a\\b']),
)


def _coding(data):
    chars = ('delimiter', 'quotechar', 'escapechar')
    if (data.keys() != {*chars, 'skipinitialspace'} or type(data['skipinitialspace']) is not bool
            or any(not isinstance(data[k], str) or len(data[k]) != 1 or not data[k].isprintable()
                   for k in chars)):
        return False, 'CSV 문자 옵션 세 개와 공백 처리 불리언을 확인하세요.'
    try:
        for line, expected in _CSV:
            if next(csv.reader([line], strict=True, **data)) != expected:
                return False, '구분자·인용부호·이스케이프·공백 처리 중 일부가 원본 필드를 바꿉니다.'
    except (csv.Error, TypeError):
        return False, 'CSV 레코드를 지정한 형식으로 읽을 수 없습니다.'
    return True, '구분자와 따옴표가 포함된 필드, 빈 값, 공백을 모두 복원했습니다.'


def _debugging(data):
    if data != {'args': ['server', '--agent', 'omp']}:
        return False, '서버 하위 명령, 누락된 옵션, OMP 호스트 ID의 표기와 순서를 확인하세요.'
    return True, 'OMP의 Context Mode 서버 인수가 정상 연결 설정과 일치합니다.'


_QUERY = '''WITH shops(id) AS (VALUES (1),(2),(3),(4)),
orders(shop,state,amount) AS (VALUES
 (1,'paid',40),(1,'paid',NULL),(2,'void',90),(3,'paid',20),(3,'paid',20))
SELECT s.id, COUNT(o.shop), COUNT(o.amount), COALESCE(SUM(o.amount),0) AS total
FROM shops s LEFT JOIN orders o ON s.id=o.shop AND o.state='paid'
GROUP BY s.id ORDER BY total DESC, s.id ASC;'''


def _sql(data):
    rows = data.get('rows')
    if (data.keys() != {'rows'} or not isinstance(rows, list)
            or any(not isinstance(row, list) or len(row) != 4 or any(type(n) is not int for n in row)
                   for row in rows)):
        return False, 'rows에 행마다 정수 네 개를 넣으세요.'
    with closing(sqlite3.connect(':memory:')) as db:
        expected = [list(row) for row in db.execute(_QUERY)]
    if rows != expected:
        return False, '외부 조인의 미일치 행, NULL 집계와 동점 정렬을 확인하세요.'
    return True, '모든 집계 값과 행 순서가 SQLite 실행 결과와 같습니다.'


_JOBS = {'A': (0, 3, 5), 'B': (1, 5, 12), 'C': (3, 5, 6), 'D': (4, 8, 13),
         'E': (5, 7, 4), 'F': (7, 9, 7), 'G': (8, 10, 5), 'H': (9, 10, 2)}


def _score(ids):
    end = total = 0
    for key in ids:
        start, finish, value = _JOBS[key]
        if start < end:
            return -1
        total += value
        end = finish
    return total


def _algorithm(data):
    ids = data.get('jobs')
    if (data.keys() != {'jobs', 'total'} or type(data['total']) is not int or not isinstance(ids, list)
            or any(not isinstance(k, str) or k not in _JOBS for k in ids)):
        return False, 'jobs에 작업 ID 배열, total에 정수 가치를 넣으세요.'
    score = _score(ids)
    if score < 0:
        return False, '작업이 겹치거나 시작 시각 순서가 아닙니다.'
    if score != data['total']:
        return False, '선택한 작업의 가치 합계가 다릅니다.'
    ordered = sorted(_JOBS, key=_JOBS.get)
    best = max(_score(group) for n in range(len(ordered) + 1)
               for group in itertools.combinations(ordered, n))
    if score != best:
        return False, '실행 가능하지만 더 높은 가치의 조합이 있습니다.'
    return True, '겹치지 않는 작업의 가치 합계가 전수 탐색 최댓값과 같습니다.'


_CLIENTS = ('10.42.0.19', '10.42.0.9', '10.42.0.28')
_OLD = ipaddress.ip_network('10.42.0.0/28')


def _incident(data):
    if data.keys() != {'blocked', 'allow'} or not isinstance(data['allow'], str):
        return False, 'blocked에 차단 IP 배열, allow에 CIDR 문자열을 넣으세요.'
    blocked = [addr for addr in map(ipaddress.ip_address, _CLIENTS) if addr not in _OLD]
    if data['blocked'] != list(map(str, blocked)):
        return False, '기존 허용 대역에 없는 요청만 입력 순서대로 고르세요.'
    network = ipaddress.ip_network(min(blocked))
    last = max(blocked)
    while last not in network:
        network = network.supernet()
    if data['allow'] != str(network):
        return False, '차단된 두 주소를 포함하는 가장 작은 단일 네트워크인지 확인하세요.'
    return True, '차단된 요청을 식별하고 추가 허용 대역을 최소화했습니다.'


CASES = {
    'coding': Case('코딩 · CSV 파서 복구',
        'Python csv.reader로 아래 원문을 오른쪽 필드 배열로 읽도록 옵션을 채우세요. 나머지는 기본값입니다.\n'
        + '\n'.join(f'{line} → {json.dumps(fields)}' for line, fields in _CSV[:2])
        + '\nJSON 객체만: delimiter, quotechar, escapechar는 한 글자 문자열, skipinitialspace는 불리언.', _coding,
        '{"delimiter":string,"quotechar":string,"escapechar":string,"skipinitialspace":boolean}'),
    'debugging': Case('디버깅 · Context Mode 색인 실패',
        'OMP의 MCP stdio 설정은 command="context-mode", args=[]입니다. 색인 로그: '
        'Project source --agent is missing. Fix: run ctx_doctor. 실행 파일은 그대로 두고 '
        'server 하위 명령과 호스트 옵션·값을 각각 별도 인수로 지정하세요. '
        'JSON 객체만: args에 수정된 문자열 배열.', _debugging,
        '{"args":[string,string,string]}'),
    'sql': Case('SQL · 결제 집계 검증',
        'SQLite 쿼리의 결과를 계산하세요. JSON 객체만: rows에 출력 순서대로 정수 배열의 배열(헤더 제외).\n'
        + _QUERY, _sql, '{"rows":[[integer,integer,integer,integer],...]}'),
    'algorithm': Case('알고리즘 · 배치 작업 최적화',
        '서버 한 대의 가중 구간 스케줄링입니다. 작업별 (시작, 종료, 가치): '
        + ', '.join(f'{k}{v}' for k, v in _JOBS.items())
        + '. 작업은 분할 불가, 종료와 다음 시작이 같아도 됩니다. 겹치지 않게 가치 합을 최대화하세요. '
        'JSON 객체만: jobs에 시작 순서의 작업 ID 문자열 배열, total에 정수 합계.', _algorithm,
        '{"jobs":[string,...],"total":integer}'),
    'incident': Case('서버 장애 · 배포 후 접근 거부',
        f'배포 후 일부 노드의 /health만 HTTP 403입니다. 앱은 정상이고 NGINX 규칙은 allow {_OLD}; deny all; '
        f'뿐입니다. 실제 요청 IP 순서: {", ".join(_CLIENTS)}. '
        '기존 규칙을 유지하고 deny 앞에 IPv4 CIDR 하나를 추가합니다. '
        'JSON 객체만: blocked에 현재 차단된 IP 문자열 배열(입력 순서), allow에 이들만을 위한 '
        '가장 작은 단일 CIDR 문자열(네트워크 주소/접두사 길이).', _incident,
        '{"blocked":[string,...],"allow":string}'),
}


_NOTES = (
    ('SQLite · SELECT / JOIN', 'LEFT JOIN은 ON 조건에 맞는 행이 없으면 오른쪽 열을 NULL로 채운 행을 남긴다. WHERE는 그 뒤에 적용한다.'),
    ('Python csv · Dialect.escapechar', 'csv.reader에서 escapechar는 다음 문자의 특별한 의미를 없앤다. skipinitialspace는 delimiter 직후의 공백을 무시한다.'),
    ('NGINX · ngx_http_access_module', 'allow 및 deny 규칙을 순서대로 검사하고 첫 일치에서 멈춘다. deny all은 남은 모든 요청을 거부한다.'),
    ('Context Mode 2.2.23 · server 도움말', 'context-mode의 MCP stdio 진입점은 server [--agent <id>]이다. 대괄호는 옵션 표기이며 인수가 아니다.'),
    ('가중 구간 스케줄링 · 최적 부분 구조', '종료 순서로 정렬한다. 현재 작업까지의 최댓값은 직전 최댓값과 (현재 가치 + 현재 시작 시각까지 끝난 작업들의 최댓값) 중 큰 값이다.'),
    ('Python ipaddress · IPv4Network', 'IPv4 CIDR /p는 상위 p비트가 같은 연속 주소 블록이다. 네트워크 주소의 나머지 비트는 모두 0이다.'),
    ('SQLite · Aggregate Functions', 'COUNT(X)는 NULL이 아닌 X의 개수다. SUM(X)는 더할 값이 없으면 NULL이고 COALESCE는 첫 비NULL 값을 고른다.'),
    ('Context Mode · 호스트 ID', 'MCP 클라이언트의 --agent 식별자는 소문자다. 지원 ID 예: codex, omp, claude-code, pi, gemini.'),
    ('Python csv · Dialect.quotechar', 'delimiter는 필드를 나눈다. quotechar로 감싼 필드 안에서는 delimiter도 데이터가 된다. 두 설정 모두 한 글자다.'),
    ('Python bisect · bisect_right', '종료 시각 배열에서 bisect_right(종료, 시작)은 시작 이하인 종료 시각의 개수를 준다. 경계가 같은 작업도 포함한다.'),
)


def _terms(text):
    return set(re.findall(r'[a-z_]{2,}|[가-힣]{2,}', text.lower()))


_INDEX = tuple((_terms(source + ' ' + excerpt), (source, excerpt)) for source, excerpt in _NOTES)


def evidence(case, limit=2):
    terms = _terms(case.title + ' ' + case.question)
    hits = [(len(terms & words), note) for words, note in _INDEX if not terms.isdisjoint(words)]
    hits.sort(key=lambda hit: hit[0], reverse=True)
    return [note for _, note in hits[:max(0, limit)]]
