"""Read-only MCP Streamable HTTP client. No subprocess, proxy, redirects or credentials."""
import hashlib
import http.client
import json
import re
import socket
import time

VERSIONS = ('2025-11-25', '2025-06-18', '2025-03-26')
ENDPOINT = re.compile(r'http://127\.0\.0\.1:([1-9][0-9]{3,4})/mcp/?')
NAME = re.compile(r'[\w.-]{1,128}')
MAX_BYTES = 2 * 1024 * 1024
MAX_PAGES = 100
MAX_TOOLS = 2000


def endpoint(settings):
    # No custom auth, headers, templates, commands, transports or query strings.
    if set(settings) - {'url', 'type', 'enabled', 'disabled'}:
        return None
    if settings.get('enabled', True) is not True or settings.get('disabled', False) is not False:
        return None
    url = settings.get('url')
    match = ENDPOINT.fullmatch(url) if isinstance(url, str) else None
    if (match and 1024 <= int(match[1]) <= 65535 and
            settings.get('type', 'http') in ('http', 'streamable-http')):
        return url


def revision(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(',', ':'), allow_nan=False).encode()).hexdigest()


def display(text):
    # Plain, short summaries only. Never forward instructions, examples or raw schemas.
    if not isinstance(text, str) or re.search(
            r'(?i)secret|password|token|api[_ -]?key|authorization|bearer|-----|://|[/\\]|@|[\w-]{28}|비밀|암호|키\s*[:=]', text):
        return ''
    return ' '.join(text.split())[:200]


class Failure(Exception):
    pass


def metadata(tool):
    if not isinstance(tool, dict) or not isinstance(tool.get('name'), str) or not NAME.fullmatch(tool['name']):
        raise Failure('도구 이름 오류')
    schema = tool.get('inputSchema')
    output = tool.get('outputSchema', {})
    if not isinstance(schema, dict) or schema.get('type') != 'object' or not isinstance(output, dict):
        raise Failure('형식 오류')
    properties = schema.get('properties', {})
    if not isinstance(properties, dict):
        raise Failure('입력 형식 오류')
    fields = sorted(k for k in properties if NAME.fullmatch(k))[:32]
    shape = output.get('type')
    if shape not in ('object', 'array', 'string', 'number', 'integer', 'boolean', 'null'):
        shape = '미확인'
    hints = tool.get('annotations')
    tags = []
    words = set(re.split(r'[^a-z0-9]+', tool['name'].lower()))
    for keywords, tag in (({'exec', 'execute', 'shell', 'run', 'eval'}, '임의 실행 가능'),
                          ({'delete', 'remove', 'purge', 'drop'}, '삭제 가능'),
                          ({'write', 'update', 'edit', 'create', 'apply'}, '쓰기 가능'),
                          ({'fetch', 'download', 'upload', 'http'}, '네트워크 가능'),
                          ({'read', 'search', 'get', 'query'}, '자료 읽기 가능')):
        if words & keywords:
            tags.append(tag)
    if isinstance(hints, dict):
        for key, label in [('destructiveHint', '삭제 가능'), ('openWorldHint', '외부 접근 가능'), ('readOnlyHint', '읽기 주장')]:
            if hints.get(key) is True and label not in tags:
                tags.append(label)
    description = display(tool.get('description'))
    return dict(name=tool['name'], summary=description, fields=fields, shape=shape, tags=tags or ['미분류'],
                revision=revision([schema, output, hints, description]))


def messages(response):
    mime = response.getheader('Content-Type', '').partition(';')[0].strip().lower()
    if mime == 'application/json':
        data = response.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise Failure('응답 크기 제한')
        yield json.loads(data)
    elif mime == 'text/event-stream':
        remaining, event = MAX_BYTES, []
        while remaining > 0:
            line = response.readline(remaining + 1)
            if not line:
                raise Failure('응답 중단')
            remaining -= len(line)
            if remaining < 0:
                break
            line = line.rstrip(b'\r\n')
            if line.startswith(b'data:'):
                event.append(line[5:].lstrip())
            elif not line and event:
                yield json.loads(b'\n'.join(event))
                event.clear()
        raise Failure('응답 크기 제한')
    else:
        raise Failure('지원하지 않는 응답')


class Connection:
    def __init__(self, url):
        if endpoint({'url': url}) is None:
            raise ValueError('대상 제한')
        self.port = int(ENDPOINT.fullmatch(url)[1])
        self.path = '/mcp/' if url.endswith('/') else '/mcp'
        self.headers = {'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream'}
        self.deadline = time.monotonic() + 12
        self.sequence = 0

    def request(self, method, params):
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError()
        conn = http.client.HTTPConnection('127.0.0.1', self.port, timeout=min(3, remaining))
        payload = dict(jsonrpc='2.0', method=method, params=params)
        notification = method == 'notifications/initialized'
        if not notification:
            self.sequence += 1
            payload['id'] = self.sequence
        try:
            conn.request('POST', self.path, json.dumps(payload), self.headers)
            with conn.getresponse() as response:
                if response.status in (401, 403, 404):
                    raise Failure('restricted')
                if notification and response.status in (200, 202, 204):
                    return
                if response.status != 200 or notification:
                    raise Failure('HTTP 응답 오류')
                session = response.getheader('Mcp-Session-Id')
                if session is not None:
                    if not re.fullmatch(r'[!-~]{1,512}', session) or self.headers.get('Mcp-Session-Id', session) != session:
                        raise Failure('restricted')
                    self.headers['Mcp-Session-Id'] = session
                for message in messages(response):
                    if not isinstance(message, dict) or message.get('jsonrpc') != '2.0':
                        raise Failure('잘못된 응답')
                    if message.get('method') == 'notifications/tools/list_changed':
                        raise Failure('changed')
                    if 'method' in message and 'id' not in message:
                        continue
                    if type(message.get('id')) is not int or message['id'] != self.sequence or 'method' in message:
                        raise Failure('응답 식별자 오류')
                    if 'error' in message:
                        raise Failure('restricted')
                    if not isinstance(message.get('result'), dict):
                        raise Failure('결과 형식 오류')
                    return message['result']
                raise Failure('응답 없음')
        finally:
            conn.close()


def discover(url):
    connection = Connection(url)
    tools, names, cursors = [], set(), set()
    result = dict(status='partial', tools=tools, version='', protocol='', reason='', pages=0)
    try:
        init = connection.request('initialize', dict(protocolVersion=VERSIONS[0], capabilities={},
                                                      clientInfo=dict(name='maru-inventory', version='1')))
        protocol = init.get('protocolVersion')
        if protocol not in VERSIONS:
            raise Failure('지원하지 않는 프로토콜')
        result['protocol'] = protocol
        connection.headers['MCP-Protocol-Version'] = protocol
        info = init.get('serverInfo', {})
        if isinstance(info, dict) and isinstance(info.get('version'), str) and NAME.fullmatch(info['version']):
            result['version'] = info['version']
        connection.request('notifications/initialized', {})
        caps = init.get('capabilities')
        if not isinstance(caps, dict) or not isinstance(caps.get('tools'), dict):
            raise Failure('도구 목록 미지원')
        params = {}
        for _ in range(MAX_PAGES):
            page = connection.request('tools/list', params)
            result['pages'] += 1
            if not isinstance(page.get('tools'), list):
                raise Failure('목록 형식 오류')
            for tool in page['tools']:
                if len(tools) >= MAX_TOOLS:
                    raise Failure('도구 수 제한')
                item = metadata(tool)
                if item['name'] in names:
                    raise Failure('중복 이름')
                tools.append(item)
                names.add(item['name'])
            if 'nextCursor' not in page:
                result['status'] = 'complete'
                break
            cursor = page['nextCursor']
            if not isinstance(cursor, str) or len(cursor) > 4096 or cursor in cursors:
                raise Failure('커서 반복 또는 오류')
            cursors.add(cursor)
            params = {'cursor': cursor}
        else:
            raise Failure('페이지 수 제한')
    except Failure as error:
        reason = str(error)
        if reason in ('restricted', 'changed'):
            tools.clear()
            result.update(status=reason, reason='권한·세션 확인 필요' if reason == 'restricted' else '도구 변경 · 다시 확인 필요')
        else:
            result['reason'] = reason
    except (TimeoutError, socket.timeout):
        result['reason'] = 'MCP 응답 시간 초과 · 서버 상태를 확인하고 다시 시도하세요.'
    except PermissionError:
        tools.clear()
        result.update(status='restricted', reason='MCP 연결이 차단되었습니다. 로컬 네트워크 접근 권한을 확인하세요.')
    except (OSError, http.client.HTTPException):
        result['reason'] = 'MCP 연결 실패 · 이 Mac에서 서버가 실행 중인지 확인하세요.'
    except (ValueError, RecursionError, OverflowError):
        result['reason'] = '응답 해석 실패'
    return result
