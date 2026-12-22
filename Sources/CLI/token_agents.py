"""Opt-in, local user instructions and stdio registrations for the default profiles."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile

import token_docs
import workbench as w
from workbench import require


# Never install hooks, grant tool permissions, or run a project-supplied command.
CLIENTS = {
    'omp': ('OMP', '.omp/agent/AGENTS.md', '.omp/agent/mcp.json',
            ('config.yml', 'RULES.md', '.mcp.json', '../plugins/package.json', '../plugins/installed_plugins.json')),
    'claude': ('Claude Code', '.claude/CLAUDE.md', '.claude.json',
               ('settings.json', 'settings.local.json', 'plugins/installed_plugins.json')),
    'codex': ('Codex', '.codex/AGENTS.md', '.codex/config.toml', ('hooks.json', 'AGENTS.override.md')),
}
LABELS = {'rtk': 'RTK 지침', 'context-mode': 'Context Mode MCP', 'qmd': 'QMD MCP'}
CHANGED = '설정 변경 감지 · 다시 확인하세요.'
PROTECTED = '기존 설정 또는 훅 감지 · 직접 확인하세요.'
LIMIT = 16 * 1024 * 1024


def _read(path, private=False):
    require(not path.is_symlink() and path.resolve() == path, '연결된 경로는 직접 관리하세요.')
    if not path.exists():
        return None
    info = path.stat()
    require(path.is_file() and info.st_uid == os.getuid() and info.st_nlink == 1 and
            not info.st_mode & (0o077 if private else 0o022) and info.st_size <= LIMIT * (8 if private else 1),
            '설정 파일 권한과 크기를 확인하세요.')
    return path.read_bytes().decode('utf-8')


def _replace(path, original, text, private=False):
    require(_read(path, private) == original, CHANGED)
    if text is None:
        path.unlink()
        return
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        stage = Path(temp.name)
    try:
        stage.write_bytes(text.encode())
        require(_read(path, private) == original, CHANGED)
        if original is None:
            os.link(stage, path)
        else:
            os.replace(stage, path)
    finally:
        stage.unlink(missing_ok=True)


def _unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), '중복된 설정 키를 확인하세요.')
    return result


def _object(text):
    data = json.loads(text, object_pairs_hook=_unique)
    require(isinstance(data, dict), '설정 형식 확인 필요')
    return data


def _hash(text):
    return hashlib.sha256(text.encode()).hexdigest() if text is not None else None


def _mentions(tool, text):
    name = 'context[-_ ]?mode' if tool == 'context-mode' else tool
    return re.search(r'(?<![a-z0-9])' + name + r'(?![a-z0-9])', text, re.I) is not None


def _guidance(command):
    return ('\n\n<!-- MARU RTK begin -->\n'
            'For a compact read-only Git summary, when permitted, use `'+shlex.quote(command)+' git status`. '
            'Use native Git for complete output. Respect all approval and sandbox rules. '
            'Do not rewrite commands automatically or send secrets to RTK.\n<!-- MARU RTK end -->\n')


def _codex(original, tool, spec, fragment):
    """Use Codex as a TOML writer/parser without letting it rewrite other servers."""
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        file = root/'config.toml'

        def call(*args):
            result = subprocess.run(['codex', 'mcp', *args], cwd=root, env=dict(os.environ, CODEX_HOME=folder),
                                    stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            require(not result.returncode, 'Codex MCP 설정 확인 실패 · 원본을 유지합니다.')
            return result.stdout

        if not fragment:
            flags = []
            for key, value in spec.get('env', {}).items():
                flags.extend(['--env', key+'='+value])
            call('add', tool, *flags, '--', spec['command'], *spec['args'])
            entry = file.read_text().strip()
            if entry.startswith('[mcp_servers]\n'):
                entry = entry[len('[mcp_servers]\n'):].lstrip()
            require(entry.startswith(('[mcp_servers.'+tool+']', '[mcp_servers.\"'+tool+'\"]')),
                    'Codex 설정 형식 확인 필요')
            fragment = '\n'+entry+'\n'
            updated = original+fragment
            file.write_bytes(updated.encode())
        else:
            updated = original.replace(fragment, '', 1)
            file.write_bytes(original.encode())
        # `list` can probe unrelated servers' OAuth state. Ask only about this
        # stdio entry, after Codex has parsed the merged file for duplicate keys.
        server = json.loads(call('get', tool, '--json'))
        transport = server['transport']
        require(server.get('enabled', True) and
                transport.get('command') == spec['command'] and transport.get('args', []) == spec['args'] and
                (transport.get('env') or {}) == spec.get('env', {}), PROTECTED)
        return updated, fragment


class _File:
    """Keep only the last undo per user file. Never send its contents to Studio."""
    def __init__(self, agent, path):
        self.agent, self.path = agent, path
        self.record = w.STATE/'token-agents'/(agent+'-'+path.name+'.json')
        self.text = _read(path)
        self.receipt = _read(self.record, True)
        self.state = _object(self.receipt) if self.receipt is not None else {}
        self.owned = self.state.get('owned', {})
        self.token = [_hash(self.text), _hash(self.receipt)]
        self.data = {}
        if path.suffix == '.json' and self.text is not None:
            self.data = _object(self.text)
            require(isinstance(self.data.get('mcpServers', {}), dict), PROTECTED)

    def save(self, text, owned, tool):
        require(text is None or len(text.encode()) <= LIMIT, '설정 크기 확인 필요')
        require(_read(self.path) == self.text, CHANGED)
        backup = dict(before=self.text, previous=self.owned, after=_hash(text), owned=owned, tool=tool)
        receipt = json.dumps(backup, ensure_ascii=False, allow_nan=False)
        _replace(self.record, self.receipt, receipt, True)
        try:
            _replace(self.path, self.text, text)
        except (OSError, ValueError):
            _replace(self.record, receipt, self.receipt, True)
            raise
        return '설정 변경 완료 · 실행 중인 앱을 종료하고 새 세션을 시작하세요.'

    def change(self, tool, spec):
        owned = self.owned.copy()
        old = owned.pop(tool, None)
        original = self.text or ''
        fragment = ''
        if tool == 'rtk':
            fragment = _guidance(spec['command'])
            updated = original.replace(fragment, '', 1) if old else original+fragment
        elif self.agent == 'codex':
            updated, fragment = _codex(original, tool, spec, old and old['fragment'])
        else:
            data = self.data.copy()
            servers = data.get('mcpServers', {}).copy()
            if old:
                del servers[tool]
            else:
                servers[tool] = spec
            data['mcpServers'] = servers
            updated = json.dumps(data, indent=2, ensure_ascii=False, allow_nan=False)+'\n'
        if not old:
            owned[tool] = dict(spec=spec, fragment=fragment)
        elif self.state['after'] == _hash(self.text) and self.state['previous'] == owned:
            # Exact undo also preserves a missing file, comments and original whitespace.
            updated = self.state['before']
        return self.save(updated, owned, tool)

    def active(self, tool):
        item = self.owned.get(tool)
        if not item:
            return False
        fragment = item['fragment']
        if fragment:
            text = self.text or ''
            if text.count(fragment) != 1:
                return False
            if tool == 'rtk':
                return fragment == _guidance(item['spec']['command'])
            # A key appended to the generated TOML table belongs to the user.
            tail = text.partition(fragment)[2]
            following = next((line.strip() for line in tail.splitlines()
                              if line.strip() and not line.lstrip().startswith('#')), '')
            return (not following or following.startswith('[')) and not _mentions(tool, text.replace(fragment, ''))
        return self.data.get('mcpServers', {}).get(tool) == item['spec']

    def conflict(self, tool, extras):
        if tool == 'rtk' and self.agent == 'codex' and extras.get('AGENTS.override.md', '').strip():
            return True
        if re.search(r'(?im)^(?:#|<!--).*?(?:managed by|generated by|chezmoi)', self.text or ''):
            return True
        if self.data:
            candidates = [json.dumps(self.data.get(key, {})) for key in ('mcpServers', 'disabledServers')]
            if self.agent == 'claude':
                for project in self.data.get('projects', {}).values():
                    if isinstance(project, dict):
                        candidates.append(json.dumps(project.get('mcpServers', {})))
        else:
            candidates = [self.text or '']
        return any(_mentions(tool, text) for text in [*candidates, *extras.values()])

    def restore_button(self, page, specs, extras):
        if not self.state or self.state['after'] != _hash(self.text):
            return
        tool = self.state['tool']
        previous = self.state['previous']
        if tool in previous and (specs.get(tool) != previous[tool]['spec'] or self.conflict(tool, extras)):
            return
        page.row(CLIENTS[self.agent][0]+' · '+self.path.name, LABELS[tool]+' 변경 직전 백업 · '+str(self.record))
        warning = ''
        if tool == 'qmd' and tool in previous:
            warning = '\n다른 프로젝트의 세션과 외부 모델에 문서가 전달될 수 있습니다.\n'+str(page.folder)
        page.action('token-undo-'+self.agent+'-'+tool, '복원',
                    str(self.path)+'\n직전 상태로 복원합니다. 변경 전에 없던 파일은 제거합니다. 새 세션부터 적용됩니다.'+warning,
                    lambda: self.save(self.state['before'], previous, tool), self.token)


def _button(page, config, name, tool, spec, extras, installed):
    title = name+' · '+LABELS[tool]
    active = config.active(tool)
    if active:
        saved = config.owned[tool]['spec']
        detail = 'MARU 설정됨'
        status = '연동됨'
        if spec != saved:
            detail += ' · 현재 도구 또는 선택한 인덱스와 다름'
            status = '설정 다름'
        spec = saved
    elif tool in config.owned or config.conflict(tool, extras):
        page.row(title, PROTECTED)
        return '기존 설정 보호'
    elif not installed:
        page.row(title, '에이전트 미설치')
        return '에이전트 없음'
    elif not spec:
        page.row(title, '도구 설치 및 프로젝트 문서 인덱스 필요' if tool == 'qmd' else '도구 설치 필요')
        return '준비 필요'
    else:
        detail = status = '미설정'
    page.row(title, detail+' · '+str(config.path))
    label = '비활성화' if active else '활성화'
    note = 'MARU가 추가한 항목만 제거합니다.' if active else {
        'rtk': '읽기 전용 git status 요약 지침을 추가합니다. 자동 명령 변환은 없습니다.',
        'context-mode': '로컬 코드 실행과 검색 도구를 제공하는 stdio MCP입니다. 훅이나 자동 승인은 설치하지 않습니다.',
        'qmd': '선택한 프로젝트 문서가 다른 프로젝트의 세션과 외부 모델에도 전달될 수 있습니다.\n'+str(page.folder),
    }[tool]
    page.action('token-'+('off-' if active else 'on-')+config.agent+'-'+tool, label,
                f'{title} {label}\n{config.path}\n{note}\n{spec["command"]}\n사용자 설정을 백업하고 새 세션부터 적용합니다.',
                lambda: config.change(tool, spec), [config.token, spec])
    return status


def panel(page, bins):
    page.row('에이전트별 설정', '이 Mac의 기본 사용자 프로필 전체에 적용됩니다. 설정과 훅을 검토하고 앱을 종료한 뒤 변경하세요. '
             '변경 전 파일은 로컬 비공개 백업으로 한 번만 보관하며, 이후 편집되면 복원하지 않습니다.')
    page.row('RTK · Context Mode', 'git status 요약 지침과 대용량 출력 처리용 MCP는 별개입니다. '
             '명령 자동 변환이나 승인 우회는 없습니다. 비밀값을 도구 입력과 로그에 넣지 마세요.')
    page.row('QMD · 프로젝트 문서', '한 에이전트에 하나의 격리 인덱스만 연결합니다. 변경 전 기존 연결을 해제하세요. '
             '검색은 searches: [{type: "lex", query: "검색어"}], rerank: false를 사용하세요. 인덱스 변경·제거 후 앱을 재시작하세요.')
    specs = {}
    if 'rtk' in bins:
        specs['rtk'] = dict(command=bins['rtk'], args=[], type='stdio')
    if page.folder and 'qmd' in bins:
        try:
            qmd = token_docs.mcp_config(page.folder)
            if qmd:
                args, env = qmd
                specs['qmd'] = dict(command=bins['qmd'], args=args, env=env, type='stdio')
        except (ValueError, OSError):
            page.row('QMD 인덱스', '격리된 문서 인덱스를 확인하세요.')
    page.matrix = []
    for agent, (name, instructions, settings, hooks) in CLIENTS.items():
        states = dict.fromkeys(LABELS, '확인 필요')
        page.matrix.append(dict(agent=name, states=states))
        if 'context-mode' in bins:
            host = 'claude-code' if agent == 'claude' else agent
            specs['context-mode'] = dict(command=bins['context-mode'], args=['server', '--agent', host], type='stdio')
        installed = shutil.which(agent)
        directory = (w.HOME/instructions).parent
        try:
            extras = {key: _read(Path(os.path.normpath(directory/key))) or '' for key in hooks}
            if agent == 'codex':
                extras['config.toml'] = _read(w.HOME/settings) or ''
        except (OSError, ValueError, RuntimeError):
            page.row(name, '훅 또는 설정 파일 경로와 권한을 확인하세요.')
            continue
        for path, tools in ((instructions, ('rtk',)), (settings, ('context-mode', 'qmd'))):
            try:
                config = _File(agent, w.HOME/path)
                for tool in tools:
                    states[tool] = _button(page, config, name, tool, specs.get(tool), extras, installed)
                config.restore_button(page, specs, extras)
            except (OSError, ValueError, RuntimeError, KeyError, TypeError, AttributeError):
                page.row(name+' · '+Path(path).name, '사용자 설정과 백업을 보호합니다. 경로·권한·형식을 확인하세요.')
