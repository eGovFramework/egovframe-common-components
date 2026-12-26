"""A single OMP RPC process. No shell, account, tools or inherited model settings."""
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import selectors
import socket
import subprocess
import sys
import threading
import time
import uuid
from http.server import HTTPServer

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gateway_session as gateway
from lab_inference import executable
from workbench import require


class Paused(Exception):
    pass


class LocalGateway(HTTPServer):
    # Reuse the signed app gateway's strict one-turn validation. Only the task
    # reference goes through OMP; its context is never forwarded to the model.
    host = gateway.Session.host
    check = gateway.Session.check
    handle_error = gateway.Session.handle_error

    def __init__(self, model, job, authorized, changes):
        self.changes = changes
        require(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._:/-]{0,100}', model) and 'cloud' not in model.lower(), '로컬 모델 이름 확인 필요')
        self.model, self.job, self.authorized = model, job, authorized
        self.prompt = 'Execute approved local task ' + str(uuid.uuid4())
        self.nonce = secrets.token_urlsafe(32)
        self.used = self.sent = False
        self.expires = time.monotonic() + 90
        self.error = None
        self.answer = None
        self.transport = None
        self.cancelled = False
        self.lock = threading.Lock()
        super().__init__(('127.0.0.1', 0), gateway.Turn)
        self.timeout = 0.2

    def cancel(self):
        # The gateway thread can still be blocked in getresponse after the OMP
        # process exits. Disconnect only this job's inference request.
        with self.lock:
            self.cancelled = True
            if self.transport:
                try:
                    self.transport.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass  # Already closed by Ollama.

    def ollama(self, route, body):
        client = http.client.HTTPConnection('127.0.0.1', 11434, timeout=100)
        try:
            client.connect()
            with self.lock:
                if self.cancelled:
                    raise Paused('실행 중지')
                self.transport = client.sock
            client.request('POST', '/api/' + route, json.dumps(body).encode(), {'Content-Type': 'application/json'})
            response = client.getresponse()
            if response.status == 429:
                raise Paused('429')
            require(response.status == 200, '로컬 모델 응답 오류')
            return json.loads(response.read(4 * 1024 * 1024))
        finally:
            with self.lock:
                self.transport = None
            client.close()

    def exchange(self):
        try:
            info = self.ollama('show', {'model': self.model})
            require(info.get('model_info') and not info.get('remote_host') and not info.get('remote_model'), '기기에 저장된 모델만 허용합니다.')
            self.authorized()
            properties = {'report': {'type':'string', 'minLength':1}}
            if self.changes:
                properties['content'] = {'type':'string', 'minLength':1}
            schema = dict(type='object', properties=properties, required=list(properties), additionalProperties=False)
            reply = self.ollama('chat', dict(model=self.model, stream=False, format=schema, options={'temperature': 0, 'num_predict': 8192},
                                         messages=[{'role': 'user', 'content': self.job}]))
            require(reply['done'] and reply.get('done_reason') != 'length', '모델 출력이 잘렸습니다.')
            self.answer = reply['message']['content']
            return self.answer
        except Paused as error:
            self.error = error
            raise
        except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
            self.error = Paused('로컬 Ollama 응답 또는 모델 확인 필요')
            raise


class Worker:
    def __init__(self, folder, model='probe', job=None, authorized=None, *, changes=False):
        self.changes = changes
        self.folder = Path(folder).resolve()
        self.model, self.job, self.authorized = model, job, authorized
        self.buffer = bytearray()
        self.id = str(uuid.uuid4())
        self.process = self.server = self.selector = None
        self.closed = threading.Event()

    def __enter__(self):
        try:
            self.start()
            return self
        except BaseException:
            self.close()
            raise

    def start(self):
        binary = executable()
        require(binary and sys.platform == 'darwin', '이 Mac의 OMP 설치를 확인하세요.')
        binary = str(Path(binary).resolve())
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=False)
        home = self.folder / 'home'
        for path in (home / '.omp/agent', self.folder / 'tmp', self.folder / 'sessions', self.folder / 'build'):
            path.mkdir(mode=0o700, parents=True)
        self.server = LocalGateway(self.model, self.job, self.authorized, self.changes)
        provider = dict(baseUrl='http://' + self.server.host + '/v1', api='openai-completions', apiKey=self.server.nonce,
                        models=[dict(id=self.model, name=self.model, input=['text'])])
        (home / '.omp/agent/models.yml').write_text(json.dumps({'providers': {'maru-team': provider}}))
        env = dict(HOME=str(home), TMPDIR=str(self.folder / 'tmp'), BUILD_DIR=str(self.folder / 'build'), PATH='/usr/bin:/bin:/usr/sbin:/sbin')
        profile = '''(version 1)
(allow default)
(deny network* file-write* process-exec process-fork)
(deny file-read-data (require-all
 (require-not (subpath (param "ROOT"))) (require-not (literal (param "BIN")))
 (require-any (subpath "/Users") (subpath "/Volumes") (subpath "/private")
              (subpath "/opt") (subpath "/Library") (subpath "/usr/local"))))
(allow process-exec (literal (param "BIN")))
(allow file-write* (subpath (param "ROOT")) (literal "/dev/null"))
(allow network-outbound (remote tcp "localhost:%d"))''' % self.server.server_port
        args = ['/usr/bin/sandbox-exec', '-D', 'ROOT=' + str(self.folder), '-D', 'BIN=' + binary, '-p', profile,
                binary, '--mode', 'rpc', '--model', 'maru-team/' + self.model, '--session-id', self.id,
                '--session-dir', str(self.folder / 'sessions'), '--no-context-files', '--no-rules', '--no-title', '--no-tools',
                '--no-extensions', '--no-skills', '--no-judge', '--no-spotlight', '--offline', '--max-time', '180']
        self.process = subprocess.Popen(args, cwd=self.folder, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, start_new_session=True)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)

    def send(self, kind, **payload):
        self.process.stdin.write(json.dumps(dict(id=self.id + kind, type=kind, **payload)).encode() + b'\n')
        self.process.stdin.flush()

    def event(self, timeout):
        if b'\n' not in self.buffer:
            if not self.selector.select(timeout):
                return None
            chunk = os.read(self.process.stdout.fileno(), 65536)
            if not chunk:
                raise ChildProcessError('OMP 종료')
            self.buffer.extend(chunk)
            require(len(self.buffer) <= 2 ** 21, 'RPC 메시지 크기 초과')
            if b'\n' not in self.buffer:
                return None
        end = self.buffer.index(10)
        message = json.loads(self.buffer[:end])
        del self.buffer[:end+1]
        return message

    def wait(self, kind, timeout=20, tick=None):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if tick:
                tick()
            if self.server.error:
                raise self.server.error
            event = self.event(0.25)
            if not event:
                continue
            name = event.get('type')
            if name in ('extension_ui_request', 'tool_execution_start', 'permission_request'):
                raise Paused('허용하지 않은 권한 요청')
            if name == 'response':
                require(event.get('success'), 'RPC 요청 실패')
                if event.get('id') == self.id + kind:
                    return event.get('data')
            elif name == kind:
                return event
        raise TimeoutError(kind)

    def ready(self, tick=None):
        require(self.wait('ready', tick=tick)['protocolVersion'] == 1, 'RPC 판본 확인 필요')
        self.send('get_state')
        model = self.wait('get_state', tick=tick)['model']
        require(model['id'] == self.model and model['baseUrl'] == 'http://' + self.server.host + '/v1', '모델 경로 불일치')
        self.send('get_session_stats')
        return self.wait('get_session_stats', tick=tick)['sessionId']

    def run(self, tick):
        def serve():
            while not self.closed.is_set() and not self.server.used:
                self.server.handle_request()
        threading.Thread(target=serve, daemon=True).start()
        tick()
        self.send('prompt', message=self.server.prompt)
        self.wait('agent_end', timeout=150, tick=tick)
        require(self.server.sent and self.server.answer, '승인된 응답 없음')
        return self.server.answer

    def close(self):
        self.closed.set()
        if self.server:
            self.server.cancel()
        if self.process:
            if self.process.poll() is None:
                try:
                    self.send('abort')
                    self.process.stdin.close()
                    self.process.wait(timeout=1)
                except (OSError, subprocess.TimeoutExpired):
                    if self.process.poll() is None:
                        self.process.kill()
                    self.process.wait()
            self.process.stdin.close()
            self.process.stdout.close()
        if self.selector:
            self.selector.close()
        if self.server:
            self.server.server_close()

    def __exit__(self, *_):
        self.close()
