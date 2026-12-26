"""Single approved public text turn. Only the signed app talks to the upstream API."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import select
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab_inference
from workbench import require

LOOP = '127.0.0.1'
LIMIT = 64 * 1024


class Session(HTTPServer):
    allow_reuse_address = False
    request_queue_size = 2

    def __init__(self, provider, model, prompt, exchange):
        require(provider in ('baze', 'compute-cheap') and isinstance(model, str) and
                re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._:/+-]{0,255}', model), '지원하지 않는 모델 식별자입니다.')
        require(isinstance(prompt, str) and 0 < len(prompt.encode()) <= 4096 and prompt == prompt.strip() and
                '\x00' not in prompt, '질문을 확인하세요.')
        self.name = 'maru-' + provider + '-' + secrets.token_hex(10)
        self.model, self.prompt, self.exchange = model, prompt, exchange
        self.nonce = secrets.token_urlsafe(32)
        self.used = self.sent = False
        self.expires = time.monotonic() + 45
        super().__init__((LOOP, 0), Turn)
        self.timeout = 0.2

    def handle_error(self, request, client_address):
        # OMP disconnects from optional discovery probes. An approved POST is
        # already marked used before contacting the app, including on failure.
        pass

    @property
    def host(self):
        return LOOP + ':' + str(self.server_port)

    def check(self, path, headers, data):
        def one(key):
            values = headers.get_all(key)
            return values[0] if values and len(values) == 1 else ''
        require(not self.used and time.monotonic() < self.expires and path == '/v1/chat/completions' and
                one('Host') == self.host and not any(k in headers for k in ('Origin', 'Transfer-Encoding', 'Forwarded', 'X-Forwarded-For')) and
                secrets.compare_digest(one('Authorization'), 'Bearer ' + self.nonce), '세션 확인 필요')
        require(isinstance(data, dict) and data.get('stream') is True and data.get('model') == self.model and
                not data.get('tools') and not data.get('functions'), '호출 범위 확인 필요')
        messages = data.get('messages')
        require(isinstance(messages, list) and len(messages) >= 2 and all(isinstance(m, dict) and m.get('role') in ('system','developer')
                for m in messages[:-1]) and isinstance(messages[-1], dict) and messages[-1].get('role') == 'user', '대화 범위 확인 필요')
        text = messages[-1].get('content')
        if isinstance(text, list) and len(text) == 2 and isinstance(text[0], dict) and text[0].get('type') == 'text':
            context = text[0].get('text')
            if isinstance(context, str) and context.startswith('<system-reminder>') and context.endswith('</system-reminder>'):
                text = text[1:]
        if isinstance(text, list) and len(text) == 1 and isinstance(text[0], dict) and text[0].get('type') == 'text':
            text = text[0].get('text')
        require(text == self.prompt, '승인한 질문과 다릅니다.')


class Turn(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(3)

    def do_POST(self):
        session = self.server
        try:
            sizes = self.headers.get_all('Content-Length')
            require(sizes and len(sizes) == 1 and sizes[0].isdigit() and 0 < int(sizes[0]) <= LIMIT, 'invalid length')
            body = self.rfile.read(int(sizes[0]))
            require(len(body) == int(sizes[0]), 'truncated')
            session.check(self.path, self.headers, json.loads(body))
        except (ValueError, TypeError, RecursionError, socket.timeout):
            self.send_error(403)
            return
        session.used = True
        # Never forward headers, history, tools or the system prompt supplied by a client.
        answer = session.exchange()
        require(isinstance(answer, str) and answer and len(answer.encode()) <= LIMIT, '응답 확인 필요')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        for delta, reason in [({'role': 'assistant', 'content': answer}, None), ({}, 'stop')]:
            chunk = dict(id='chatcmpl-maru', object='chat.completion.chunk', created=int(time.time()), model=session.model,
                         choices=[dict(index=0, delta=delta, finish_reason=reason)])
            self.wfile.write(b'data: ' + json.dumps(chunk).encode() + b'\n\n')
        self.wfile.write(b'data: [DONE]\n\n')
        session.sent = True


def run(provider, model, prompt, exchange):
    binary = lab_inference.executable()
    require(binary and os.path.isabs(binary), 'OMP 실행 파일을 확인하세요.')
    with tempfile.TemporaryDirectory(prefix='maru-gateway-') as tmp, Session(provider, model, prompt, exchange) as session:
        config = Path(tmp)/'.omp/agent/models.yml'
        config.parent.mkdir(parents=True, mode=0o700)
        entry = dict(baseUrl='http://' + session.host + '/v1', api='openai-completions', apiKey=session.nonce,
                     models=[dict(id=model, name=model, input=['text'])])
        with config.open('x') as file:
            json.dump(dict(providers={session.name: entry}), file)
        env = dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=tmp, TMPDIR=tmp, USER=os.environ.get('USER', ''))
        selector = session.name + '/' + model
        result = subprocess.run([binary,'models',session.name,'--no-extensions','--json'], cwd=tmp, env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
        require(result.returncode == 0 and any(m.get('selector') == selector for m in json.loads(result.stdout)['models']),
                '격리된 OMP 제공자 확인 실패')
        args = [binary, '-p', '--model', selector, '--no-session', '--no-title', '--no-context-files', '--no-skills',
                '--no-rules', '--no-extensions', '--no-tools', '--offline', '--no-judge', '--no-spotlight',
                '--max-time', '80', '--system-prompt', 'Answer the approved public question.']
        with tempfile.TemporaryFile(dir=tmp) as output, subprocess.Popen(
                args, env=env, cwd=tmp, stdin=subprocess.PIPE, stdout=output, stderr=subprocess.DEVNULL) as proc:
            try:
                proc.stdin.write(prompt.encode())
                proc.stdin.close()
                while not session.used and proc.poll() is None and time.monotonic() < session.expires:
                    session.handle_request()
                require(session.sent, '승인한 OMP 호출을 확인할 수 없습니다.')
                require(proc.wait(timeout=10) == 0 and output.tell() > 0, 'OMP 응답 수신 실패')
            finally:
                if proc.poll() is None:
                    proc.kill()


def receive():
    require(select.select([sys.stdin], [], [], 40)[0], '응답 시간 초과')
    line = sys.stdin.buffer.readline(LIMIT * 6 + 1024)
    require(line.endswith(b'\n'), '연결 종료')
    return json.loads(line)


def exchange():
    print('approved', flush=True)
    return receive()['answer']


if __name__ == '__main__':
    os.umask(0o077)
    try:
        data = receive()
        run(data['provider'], data['model'], data['prompt'], exchange)
        print('received', flush=True)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError, subprocess.SubprocessError):
        sys.exit(2)
