"""Owner-only mobile endpoint behind a foreground Tailscale Serve session."""
import json
import os
import re
import secrets
import signal
import socketserver
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import parse_qs

import herdr_spaces
from herdr_spaces import PromptError
import session_permissions
import space_memory


TAILSCALE = '/usr/local/bin/tailscale'
STATIC = {
    '/': ('mobile.html', 'text/html; charset=utf-8'),
    '/mobile.js': ('mobile.js', 'text/javascript; charset=utf-8'),
    '/mobile.css': ('mobile.css', 'text/css; charset=utf-8'),
    '/manifest.webmanifest': ('manifest.webmanifest', 'application/manifest+json'),
    '/sw.js': ('sw.js', 'text/javascript; charset=utf-8'),
    '/icon-192.png': ('icon-192.png', 'image/png'),
    '/icon-512.png': ('icon-512.png', 'image/png'),
    '/apple-touch-icon.png': ('apple-touch-icon.png', 'image/png'),
}
POST_FIELDS = {
    '/api/start': {'project', 'kind', 'permission', 'predictions'},
    '/api/memory': {'project', 'action'},
    '/api/prompt': {'project', 'agent', 'text'},
    '/api/suggest': {'project', 'agent', 'previous', 'reply', 'draft'},
}
KINDS = herdr_spaces.KINDS
SOURCE = frozenset('py swift c cpp h m mm go rs java kt kts rb php js jsx ts tsx vue svelte css scss html md rst sh sql dart cs'.split())
SKIP = frozenset('build dist target vendor node_modules pods deriveddata coverage venv __pycache__ out'.split())
PRIVATE = re.compile(r'credential|secret|token|password|passwd|private|keychain|wallet|auth|api[-_]?key|id_rsa|id_ed25519|비밀|비밀번호|인증서|(?:^|[._-])(?:env|keys?|pem|p12|pfx|keystore)(?:[._-]|$)', re.I)


def files(project_id, query):
    """List source names only; descend relative to open directories, never links."""
    if not isinstance(query, str) or len(query) > 256:
        raise ValueError('파일 검색어를 확인하세요.')
    root = herdr_spaces.personal_path(project_id)
    needle = query.casefold()
    matches = []
    remaining = 6000

    def visit(name, parent=None, prefix='', depth=0):
        nonlocal remaining
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        try:
            with os.scandir(fd) as entries:
                for entry in entries:
                    if remaining <= 0 or len(matches) >= 30:
                        break
                    remaining -= 1
                    part = entry.name
                    if (part.startswith(('.', '-')) or not re.fullmatch(r'[\w.-]+', part)
                            or part.casefold() in SKIP or PRIVATE.search(part)):
                        continue
                    relative = prefix + part
                    try:
                        if depth < 8 and entry.is_dir(follow_symlinks=False):
                            visit(part, fd, relative + '/', depth + 1)
                        elif (needle in relative.casefold() and part.rpartition('.')[2].lower() in SOURCE
                              and entry.is_file(follow_symlinks=False)):
                            matches.append(relative)
                    except OSError:
                        continue  # A child vanished or isn't readable.
        finally:
            os.close(fd)

    try:
        visit(root)
    except OSError:
        raise ValueError('프로젝트 폴더를 열 수 없습니다.') from None
    return sorted(matches, key=str.casefold)


def _projects(snapshot):
    projects = []
    for row in snapshot['projects']:
        if row['group'] != 'personal' or not row.get('personalAllowed',True):
            continue
        project = {k: row[k] for k in ('id', 'name', 'group', 'space', 'running', 'working', 'permission', 'predictions')}
        project['agents'] = [{k: a[k] for k in ('id', 'name', 'kind', 'state')}
                             for a in row['agents'] if a['kind'] in KINDS]
        projects.append(project)
    return projects


class _Handler(BaseHTTPRequestHandler):
    timeout = 8

    def log_message(self, *args):
        # URLs can contain private filenames.
        pass

    def send_error(self, code, message=None, explain=None):
        if getattr(self, 'path', None) == '/api/prompt':
            return self._json({'delivery': 'not_sent', 'error': '전송하지 않았습니다. 입력 내용을 확인하고 새로고침하세요.'}, code)
        self._json({'error': '지원하지 않는 요청입니다.'}, code)

    def _send(self, status, mime, data):
        self.send_response_only(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        # WebKit sends Origin: null on same-origin POST under no-referrer.
        self.send_header('Referrer-Policy', 'same-origin')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        self.send_header('Content-Security-Policy', "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; "
                         "form-action 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; "
                         "img-src 'self'; manifest-src 'self'; worker-src 'self'")
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(data)

    def _json(self, obj, code=200):
        self._send(code, 'application/json; charset=utf-8', json.dumps(obj, ensure_ascii=False).encode())

    def _authorized(self):
        # Serve preserves the HTTPS Host and replaces forwarded and identity headers.
        values = self.headers.get_all
        origin = values('Origin', [])
        if (values('Host') != [self.server.host] or values('X-Forwarded-Host') != [self.server.host]
                or values('X-Forwarded-Proto') != ['https'] or 'Tailscale-Funnel-Request' in self.headers
                or values('Tailscale-User-Login') != [self.server.owner]):
            return False
        if self.command == 'GET' and not origin:
            return True
        if origin != ['https://' + self.server.host]:
            return False
        if self.command == 'GET':
            return True
        tokens = values('X-Maru-CSRF', [])
        return len(tokens) == 1 and tokens[0].isascii() and secrets.compare_digest(tokens[0], self.server.csrf)

    def _dispatch(self):
        if not self._authorized():
            if self.path == '/api/prompt':
                return self._json({'delivery': 'not_sent', 'error': '전송하지 않았습니다. 접근 권한을 확인하고 새로고침하세요.'}, 403)
            return self._json({'error': '접근이 거부되었습니다.'}, 403)
        if len(self.path) > 4096 or 'Transfer-Encoding' in self.headers:
            return self.send_error(400)
        try:
            if self.command == 'POST':
                return self._post()
            path, _, query = self.path.partition('?')
            if path in STATIC:
                name, mime = STATIC[path]
                return self._send(200, mime, Path(__file__).with_name(name).read_bytes())
            if path == '/api/state':
                return self._state(herdr_spaces.inventory())
            if path == '/api/files':
                args = parse_qs(query, keep_blank_values=True, strict_parsing=True, max_num_fields=2)
                if args.keys() != {'project', 'q'}:
                    return self.send_error(400)
                return self._json({'files': files(args['project'][0], args['q'][0])})
            self.send_error(404)
        except PromptError as error:
            self._json({'error': str(error), 'delivery': error.delivery}, 400 if error.delivery == 'not_sent' else 502)
        except (ValueError, RecursionError):
            self._json({'error': '요청 또는 에이전트 상태를 확인하세요.'}, 400)
        except (OSError, RuntimeError, subprocess.SubprocessError):
            self._json({'error': '서비스에 연결할 수 없습니다.'}, 503)

    do_GET = do_POST = _dispatch

    def _state(self, snapshot):
        projects = _projects(snapshot)
        self._json({'projects': projects, 'csrf': self.server.csrf,
                    'predictions': projects[0]['predictions'] if projects else False})

    def _post(self):
        fields = POST_FIELDS.get(self.path)
        if not fields:
            return self.send_error(404)
        if (len(self.headers.get_all('Content-Type', [])) != 1
                or self.headers.get_content_type() != 'application/json' or 'Content-Encoding' in self.headers):
            return self.send_error(415)
        lengths = self.headers.get_all('Content-Length', [])
        if len(lengths) != 1 or not re.fullmatch('[0-9]{1,8}', lengths[0]):
            return self.send_error(400)
        size = int(lengths[0])
        if size > 32768:
            return self.send_error(413)
        body = self.rfile.read(size)
        if len(body) != size:
            return self.send_error(400)
        try:
            data = json.loads(body.decode())
        except (ValueError, RecursionError):
            return self.send_error(400)
        if (not isinstance(data, dict) or data.keys() != fields
                or not all(isinstance(v, bool if k=='predictions' else str) for k,v in data.items())):
            return self.send_error(400)
        project = data['project']
        if self.path == '/api/memory':
            path = herdr_spaces.personal_path(project)
            return self._json(space_memory.status(path,data['action']))
        if self.path == '/api/start':
            if data['kind'] not in KINDS:
                return self.send_error(400)
            return self._state(herdr_spaces.start(project, data['kind'], data['permission'], data['predictions']))
        agent = data['agent']
        try:
            projects = _projects(herdr_spaces.inventory())
        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
            return self.send_error(503)
        # An agent name must resolve to exactly one current personal destination.
        matches = [(p['id'], a['state']) for p in projects for a in p['agents'] if a['id'] == agent]
        if len(matches) != 1 or matches[0][0] != project:
            return self.send_error(403)
        if self.path == '/api/suggest':
            path = herdr_spaces.personal_path(project)
            suggestions = (space_memory.predict(path,agent,data['previous'],data['reply'],data['draft'])
                           if session_permissions.predictions_enabled() else [])
            return self._json({'suggestions': suggestions})
        if matches[0][1] not in herdr_spaces.READY:
            return self.send_error(409)
        # Herdr rechecks personal scope, pane ownership, idle state and prompt
        # safety at dispatch time, not against the browser's last snapshot.
        reply = herdr_spaces.prompt(project, agent, data['text'])
        self._json({'text': reply['text'], 'state': reply['state']})


def _from_tailscale(peer, port):
    # macOS sandboxed Serve cannot target Unix sockets. A local process can forge
    # HTTP headers; verify the kernel's owner of this exact reverse TCP tuple first.
    if peer[0] != '127.0.0.1':
        return False
    try:
        rows = subprocess.check_output(['/usr/sbin/netstat','-anv','-p','tcp'], timeout=2,
                                       stderr=subprocess.DEVNULL, text=True, errors='replace')
        for line in rows.splitlines():
            fields = line.split()
            if len(fields)<11 or fields[3:6] != [f'127.0.0.1.{peer[1]}', f'127.0.0.1.{port}', 'ESTABLISHED']:
                continue
            pid = fields[10].rpartition(':')[2]
            if not pid.isdecimal():
                return False
            proc = subprocess.check_output(['/bin/ps','-ww','-p',pid,'-o','uid=,comm='],
                                           timeout=2,stderr=subprocess.DEVNULL,text=True).strip()
            return bool(re.fullmatch(r'0\s+/Library/SystemExtensions/[A-Fa-f0-9-]+/'
                                     r'io\.tailscale\.ipn\.macsys\.network-extension\.systemextension/'
                                     r'Contents/MacOS/io\.tailscale\.ipn\.macsys\.network-extension',proc))
    except (OSError,subprocess.SubprocessError,UnicodeError):
        pass
    return False


class _Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    timeout = 0.25

    def __init__(self, host, owner):
        self.host, self.owner = host, owner
        self.csrf = secrets.token_urlsafe(32)
        self.slots = threading.BoundedSemaphore(8)
        super().__init__(('127.0.0.1',0), _Handler)

    def verify_request(self, request, client_address):
        return _from_tailscale(client_address,self.server_address[1]) and self.slots.acquire(blocking=False)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        # Never send tracebacks, prompts or agent output to the GUI's logs.
        pass


def _status(*args):
    try:
        result = subprocess.run([TAILSCALE, *args, 'status', '--json'], check=True, timeout=3,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        data = json.loads(result.stdout)
        if isinstance(data, dict):
            return data
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    raise ValueError('Tailscale 연결 및 Serve 상태를 확인하세요.')


def _identity(status):
    node = status.get('Self') or {}
    domain = (node.get('DNSName') or '').rstrip('.').lower()
    uid = node.get('UserID')
    user = (status.get('User') or {}).get(str(uid)) or {}
    login = user.get('LoginName')
    if (status.get('BackendState') != 'Running' or not uid or node.get('Tags')
            or not login or not login.isascii() or not login.isprintable() or not login.strip()
            or not re.fullmatch(r'[a-z0-9.-]+', domain) or domain not in (status.get('CertDomains') or [])):
        raise ValueError('Tailscale 소유자 계정과 HTTPS 인증서 도메인을 확인하세요.')
    return domain, login


def _port(config):
    taken = set()
    for cfg in (config, *(config.get('Foreground') or {}).values()):
        taken.update(cfg.get('TCP') or {})
        for field in ('Web', 'AllowFunnel'):
            taken.update(key.rpartition(':')[2] for key in (cfg.get(field) or {}))
    for port in range(8443, 8449):
        if str(port) not in taken:
            return port
    raise ValueError('사용 가능한 Tailscale Serve 포트가 없습니다.')


def _published(config, host, target):
    for cfg in (config.get('Foreground') or {}).values():
        site = (cfg.get('Web') or {}).get(host) or {}
        handler = (site.get('Handlers') or {}).get('/') or {}
        listener = (cfg.get('TCP') or {}).get(host.rpartition(':')[2]) or {}
        if listener.get('HTTPS') and handler.get('Proxy') == target:
            return not any((c.get('AllowFunnel') or {}).get(host) for c in (config, cfg))
    return False


def serve(ready):
    parent = os.getppid()
    stop = threading.Event()
    old = signal.signal(signal.SIGTERM, lambda *_: stop.set())

    def active():
        return not stop.is_set() and parent != 1 and os.getppid() == parent

    try:
        domain, login = _identity(_status())
        port = _port(_status('serve'))
        host = f'{domain}:{port}'
        with _Server(host, login) as server:
            target = 'http://127.0.0.1:' + str(server.server_address[1])
            if not active():
                return
            child = subprocess.Popen([TAILSCALE, 'serve', f'--https={port}', target],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, start_new_session=True)
            try:
                deadline = time.monotonic() + 10
                while active() and child.poll() is None and time.monotonic() < deadline:
                    if _published(_status('serve'), host, target):
                        if active() and child.poll() is None:
                            ready('https://' + host + '/')
                        while active() and child.poll() is None:
                            server.handle_request()
                        break
                    stop.wait(0.2)
                if active():
                    raise ValueError('Tailscale Serve를 시작하거나 유지할 수 없습니다. HTTPS 설정을 확인하세요.')
            finally:
                # The macOS CLI is a shell wrapper; stop its foreground child too.
                if child.poll() is None:
                    try:
                        os.killpg(child.pid,signal.SIGINT)
                        child.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        os.killpg(child.pid,signal.SIGKILL)
                        child.wait()
                    except ProcessLookupError:
                        child.wait()
    finally:
        signal.signal(signal.SIGTERM, old)
