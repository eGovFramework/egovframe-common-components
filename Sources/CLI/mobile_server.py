"""Owner-only mobile endpoint behind a foreground Tailscale Serve session."""
import ipaddress
import json
import os
import re
import secrets
import signal
import socketserver
import subprocess
import threading
import time
import unicodedata
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import parse_qs

import herdr_spaces
from herdr_spaces import PromptError
import mobile_resume as resume
import session_permissions
import space_memory
from workbench import require
from workspace_map import digest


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
    '/api/pair': set(),
    '/api/receipt': {'request'},
    '/api/cancel': {'request'},
    '/api/start': {'project', 'kind', 'permission', 'predictions'},
    '/api/memory': {'project', 'action'},
    '/api/resume': {'task'},
    '/api/prompt': {'project', 'agent', 'text'},
    '/api/suggest': {'project', 'agent', 'previous', 'reply', 'draft'},
}
READ_PATHS = {'/api/session', '/api/status', '/api/review/resume', '/api/resume', '/api/cancel', '/api/receipt'}
KINDS = herdr_spaces.KINDS
SOURCE = frozenset('py swift c cpp h m mm go rs java kt kts rb php js jsx ts tsx vue svelte css scss html md rst sh sql dart cs'.split())
SKIP = frozenset('build dist target vendor node_modules pods deriveddata coverage venv __pycache__ out'.split())
PRIVATE = re.compile(r'credential|secret|token|password|passwd|private|keychain|wallet|auth|api[-_]?key|id_rsa|id_ed25519|비밀|비밀번호|인증서|(?:^|[._-])(?:env|keys?|pem|p12|pfx|keystore)(?:[._-]|$)', re.I)


def files(project_id, query):
    """List source names only; descend relative to open directories, never links."""
    if not isinstance(query, str) or len(query) > 256:
        raise ValueError('파일 검색어를 확인하세요.')
    root = herdr_spaces.personal_path(project_id)
    needle = unicodedata.normalize('NFC', query).casefold()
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
                            or part.casefold() in SKIP or PRIVATE.search(unicodedata.normalize('NFC', part))):
                        continue
                    relative = prefix + part
                    try:
                        if depth < 8 and entry.is_dir(follow_symlinks=False):
                            visit(part, fd, relative + '/', depth + 1)
                        elif (part.rpartition('.')[2].lower() in SOURCE
                              and (not needle or needle in unicodedata.normalize('NFC', relative).casefold())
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


def _peer(headers, host, owner):
    # Only trust Serve after the kernel check. Bind each browser to one current,
    # untagged device belonging to the same user, never to an advertised name.
    values = headers.get_all('X-Forwarded-For', [])
    require(len(values) == 1 and os.stat('/dev/console').st_uid == os.getuid(), resume.CHANGED)
    address = str(ipaddress.ip_address(values[0]))
    status = _status()
    require(_identity(status) == (host.rpartition(':')[0], owner), resume.CHANGED)
    node = status['Self']
    matches = [p for p in (status.get('Peer') or {}).values() if address in (p.get('TailscaleIPs') or ())]
    require(len(matches) == 1, resume.CHANGED)
    peer = matches[0]
    require(node.get('ID') and peer.get('ID') and peer.get('PublicKey') and peer.get('UserID') == node['UserID']
            and not peer.get('Tags') and not peer.get('Expired') and not peer.get('ShareeNode'), resume.CHANGED)
    return digest(node['ID'], host, owner, address, peer['ID'], peer['PublicKey'])


def _projects(snapshot):
    projects = []
    verified = {(t['project'], t['agent']): key for key, t in resume.targets(snapshot).items()}
    for row in snapshot['projects']:
        if row['group'] != 'personal' or not row['personalAllowed']:
            continue
        project = {k: row[k] for k in ('id', 'name', 'group', 'space', 'permission', 'predictions')}
        agents = []
        for agent in row['agents']:
            task = verified.get((row['id'], agent['id']))
            if task and agent['kind'] in KINDS:
                agents.append(dict(task=task, **{k:agent[k] for k in ('id','name','kind','state')}))
        project.update(agents=agents, running=len(agents), working=sum(a['state']=='working' for a in agents))
        projects.append(project)
    return projects


def _stamp(path):
    try:
        info = path.stat()
        return info.st_ino, info.st_ctime_ns
    except FileNotFoundError:
        return None


def _policy_stamp():
    return _stamp(session_permissions._path())


def _memory_revision(path, view):
    return [resume.identity(path), _stamp(space_memory._location(path)[0]), view]


class _Denied(ValueError):
    pass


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

    def _access(self):
        if not self.server.active():
            raise _Denied()
        try:
            binding = _peer(self.headers, self.server.host, self.server.owner)
            scope = resume.access(self.server.share, self.device, binding)
        except (OSError, ValueError):
            try:
                resume.revoke(self.device, self.server.share)
            except (OSError, ValueError):
                pass  # The share may already have stopped.
            raise _Denied() from None
        if self.path != '/api/session' and (scope == 'pending' or
                (scope != 'chat' and self.path not in READ_PATHS)):
            raise _Denied()
        return scope

    def _private(self, value):
        self._access()  # A project scan or an agent reply can outlive revocation.
        if self.policy != _policy_stamp() and self.path != '/api/receipt':
            raise _Denied()
        return self._json(value)

    def _dispatch(self):
        if not self._authorized() or not self.server.active():
            return self._json({'delivery': 'not_sent', 'error': '접근이 거부되었습니다.'}, 403)
        if len(self.path) > 4096 or 'Transfer-Encoding' in self.headers:
            return self.send_error(400)
        try:
            path, _, query = self.path.partition('?')
            if self.command == 'GET' and path in STATIC:
                name, mime = STATIC[path]
                return self._send(200, mime, Path(__file__).with_name(name).read_bytes())
            if self.command == 'GET' and path == '/api/connect':
                return self._json({'csrf': self.server.csrf})
            if self.path != '/api/pair':
                tokens = self.headers.get_all('X-Maru-Device', [])
                if len(tokens) != 1 or not re.fullmatch('[0-9a-f]{64}', tokens[0]):
                    raise _Denied()
                self.device = digest(self.server.share, tokens[0])
                scope = self._access()
                self.policy = _policy_stamp()
            if self.command == 'POST':
                return self._post()
            if path == '/api/session':
                return self._json(dict(scope=scope))
            if path == '/api/status':
                snapshot = herdr_spaces.inventory()
                if resume.spaces.SESSION in snapshot.get('failed', ()):
                    raise OSError(resume.CHANGED)
                tasks = resume.targets(snapshot)
                return self._private(dict(checked=int(time.time()), tasks=[
                    dict(id=key, state=t['state'], version=self._version(key, t['state']))
                    for key, t in tasks.items()]))
            if path == '/api/state':
                return self._private(self._state(herdr_spaces.inventory()))
            if path == '/api/files':
                args = parse_qs(query, keep_blank_values=True, strict_parsing=True, max_num_fields=2)
                if args.keys() != {'project', 'q'}:
                    return self.send_error(400)
                return self._private({'files': files(args['project'][0], args['q'][0])})
            self.send_error(404)
        except _Denied:
            self._json({'delivery': 'uncertain' if getattr(self, 'dispatched', False) else 'not_sent',
                        'error': '기기 확인이 만료되었습니다. Mac에서 다시 연결하세요.'}, 403)
        except PromptError as error:
            self._json({'error': str(error), 'delivery': error.delivery}, 400 if error.delivery == 'not_sent' else 502)
        except (ValueError, RecursionError, KeyError, TypeError):
            self._json({'error': resume.CHANGED, 'delivery': 'uncertain' if getattr(self, 'dispatched', False)
                        else 'not_sent'}, 409)
        except (OSError, RuntimeError, subprocess.SubprocessError):
            self._json({'error': '서비스에 연결할 수 없습니다.', 'delivery': 'uncertain' if
                        getattr(self, 'dispatched', False) else 'not_sent'}, 503)
        finally:
            if hasattr(self, 'claim'):
                # A consumed review without a durable claim never reached the executor.
                with self.server.mutex:
                    self.claim['delivery'] = 'not_sent'

    do_GET = do_POST = _dispatch

    def _version(self, task, value):
        return digest(self.server.share, task, value, _policy_stamp(), self.server.versions.get(task, 0))

    def _state(self, snapshot):
        projects = _projects(snapshot)
        raw = {p['id']:p for p in snapshot['projects']}
        for project in projects:
            project['version'] = self._version(project['id'], resume.project_revision(raw[project['id']]))
            for agent in project['agents']:
                agent['version'] = self._version(agent['task'], agent['state'])
        return dict(projects=projects, checked=int(time.time()),
                    predictions=projects[0]['predictions'] if projects else False)

    def _post(self):
        review = self.path.startswith('/api/review/')
        path = self.path.replace('/api/review/', '/api/', 1)
        fields = POST_FIELDS.get(path)
        if fields is None:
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
        if not isinstance(data, dict) or not all(isinstance(v, bool if k=='predictions' else str)
                                                 for k,v in data.items()):
            return self.send_error(400)
        verb = path.rsplit('/', 1)[1]
        action = data.get('action') if verb == 'memory' else verb
        write = verb in ('prompt', 'start', 'resume') or (verb == 'memory' and action in ('enable', 'disable'))
        if write:
            fields = fields | {'version' if review else 'request'}
        if (review and not write) or data.keys() != fields:
            return self.send_error(400)
        if verb == 'pair':
            key = secrets.token_hex(32)
            binding = _peer(self.headers, self.server.host, self.server.owner)
            code = resume.pair(self.server.share, digest(self.server.share, key), binding)
            return self._json(dict(device=key, code=code))
        if verb == 'receipt':
            with self.server.mutex:
                result = self._receipt(data['request'])
            return self._private(result)
        if verb == 'cancel':
            with self.server.mutex:
                self._take(data['request'], 'not_sent')
            return self._json(dict(delivery='not_sent'))
        if write:
            return self._write(verb, action, data, review)
        project = data['project']
        if verb == 'memory' and action == 'status':
            path = herdr_spaces.personal_path(project)
            result = space_memory.status(path)
            result['version'] = self._version(project, _memory_revision(path, result))
            return self._private(result)
        if verb == 'suggest':
            self._agent(herdr_spaces.inventory(), data)
            path = herdr_spaces.personal_path(project)
            suggestions = (space_memory.predict(path,data['agent'],data['previous'],data['reply'],data['draft'])
                           if session_permissions.predictions_enabled() else [])
            return self._private({'suggestions': suggestions})
        return self.send_error(400)

    def _agent(self, snapshot, data):
        matches = [(p['id'], a) for p in _projects(snapshot) for a in p['agents'] if a['id'] == data['agent']]
        if len(matches) != 1 or matches[0][0] != data['project']:
            raise _Denied()
        return matches[0][1]

    def _target(self, verb, data):
        if verb == 'memory':
            path = herdr_spaces.personal_path(data['project'])
            view = space_memory.status(path)
            require(view['enabled'] == (data['action'] == 'disable'), resume.CHANGED)
            return data['project'], _memory_revision(path, view), None
        snapshot = herdr_spaces.inventory()
        if verb == 'resume':
            task = data['task']
            target = resume.targets(snapshot)[task]
            return task, target['state'], target
        if verb == 'prompt':
            agent = self._agent(snapshot, data)
            require(agent['state'] in herdr_spaces.READY, resume.CHANGED)
            return agent['task'], agent['state'], None
        project = next((p for p in snapshot['projects'] if p['id'] == data['project']), None)
        require(project and project['group'] == 'personal' and project['personalAllowed']
                and data['permission'] == project['permission'] and data['predictions'] == project['predictions']
                and data['kind'] in KINDS, resume.CHANGED)
        return project['id'], resume.project_revision(project), None

    def _receipt(self, request):
        review = self.server.reviews.get(request)
        if not review:
            return resume.receipt(self.server.share, self.device, request)
        require(review['device'] == self.device, resume.CHANGED)
        now = int(time.time())
        if 'delivery' not in review and review['expires'] <= now:
            review['delivery'] = 'not_sent'
        return dict(request=request, delivery=review.get('delivery', 'processing'), checked=now)

    def _take(self, request, delivery):
        approval = self.server.reviews.get(request)
        require(approval and approval['device'] == self.device and 'delivery' not in approval, resume.CHANGED)
        approval['delivery'] = delivery
        return approval

    def _write(self, verb, action, data, review):
        server = self.server
        if review:
            expected = data.pop('version')
        else:
            request = data.pop('request')
            with server.mutex:
                if request not in server.reviews or 'delivery' in server.reviews[request]:
                    # A replay is never a fresh submission, including after a lost response.
                    result = self._receipt(request)
                    return self._json(dict(result, error='이미 처리한 요청입니다. 영수증을 확인하세요.'), 409)
                approval = self.claim = self._take(request, 'processing')
                expected = approval['version']
                require(approval['input'] == digest(action, data), resume.CHANGED)
        task, value, destination = self._target(verb, data)
        self._access()
        with server.mutex:
            now = int(time.time())
            require(expected == self._version(task, value), resume.CHANGED)
            if review:
                server.reviews = {k:v for k,v in server.reviews.items()
                                  if v['expires'] + 120 > now or v.get('delivery') == 'processing'}
                require(len(server.reviews) < 128, resume.CHANGED)
                request = secrets.token_hex(16)
                server.reviews[request] = dict(version=expected, device=self.device, input=digest(action, data),
                                               expires=now+90)
                return self._json(dict(request=request, expires=now+90, task=task[:8]))
            require(approval['expires'] > now, resume.CHANGED)
            target = destination or data
            policy = _policy_stamp()
            resume.begin(server.share, self.device, request, action, task,
                         project=target['project'], agent=target.get('agent',''))
            del server.reviews[request]
            del self.claim
            server.versions[task] = server.versions.get(task, 0) + 1
        self.dispatched = True
        if verb == 'resume':
            return self._private(resume.receipt(server.share, self.device, request))

        def check(current=None):
            self._access()
            require(time.time() < approval['expires'] and policy == _policy_stamp()
                    and (current is None or current == value), resume.CHANGED)

        delivery = 'not_sent'
        try:
            check()
            delivery = 'uncertain'
            if verb == 'prompt':
                reply = herdr_spaces.prompt(data['project'], data['agent'], data['text'], check=check)
                if self._agent(herdr_spaces.inventory(), data)['task'] != task:
                    raise _Denied()
                result = dict(text=reply['text'], state=reply['state'])
            elif verb == 'start':
                snapshot = herdr_spaces.start(data['project'], data['kind'], data['permission'],
                                              data['predictions'], check=check)
                result = self._state(snapshot)
            else:
                path = herdr_spaces.personal_path(data['project'])

                def check_memory(current):
                    nonlocal delivery
                    delivery = 'not_sent'
                    check(_memory_revision(path, current))
                    delivery = 'uncertain'

                result = space_memory.status(path, action, check=check_memory)
            delivery = 'sent'
        except PromptError as error:
            delivery = error.delivery
            raise
        finally:
            resume.finish(request, delivery)
            self.dispatched = delivery != 'not_sent'
        return self._private(result)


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
        self.share = secrets.token_hex(16)
        self.active = lambda: False
        self.mutex = threading.Lock()
        self.versions = {}
        self.reviews = {}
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
                        with resume.serving(server.share):
                            server.active = lambda: active() and child.poll() is None
                            try:
                                if server.active():
                                    ready('https://' + host + '/')
                                while server.active():
                                    server.handle_request()
                            finally:
                                server.active = lambda: False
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
