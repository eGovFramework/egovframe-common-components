"""Passive declarations by default. Revalidate the exact selection before any deeper read."""
import json
from pathlib import Path
import re
import signal
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import capabilities_mcp as mcp
import capabilities_skills as skills
from capabilities_skills import NAME, document
import graph_clients
import portfolio
import workbench as w


class _Notice(ValueError):
    """Only fixed, user-facing messages may cross the CLI boundary."""


class _Deadline(Exception):
    """Unlike TimeoutError, not caught by best-effort filesystem scans."""


def declared_tools(settings):
    # Literal metadata only. An allowlist is a policy, not a declaration of available tools.
    tools = settings.get('tools')
    if isinstance(tools, dict):
        tools = list(tools)
    if not isinstance(tools, list) or len(tools) > mcp.MAX_TOOLS:
        return None
    names = []
    for entry in tools:
        name = entry.get('name') if isinstance(entry, dict) else entry
        if not isinstance(name, str) or not mcp.NAME.fullmatch(name) or not mcp.display(name):
            return None
        names.append(name)
    return sorted(names) if len(names) == len(set(names)) else None


def server(scope, source, path, name, settings, client=False):
    disabled = settings.get('disabled') is True or settings.get('enabled') is False
    modes = settings.get('modes', {})
    modes = sorted(x for x in modes if NAME.fullmatch(x)) if isinstance(modes, dict) else []
    state = '비활성' if disabled else ('설정됨' if client else '선언됨')
    transport = 'HTTP' if 'url' in settings else ('stdio' if 'command' in settings else '미확인')
    if disabled:
        reason = '비활성화된 MCP 서버입니다. 원본 설정에서 활성화 상태를 확인하세요.'
    elif not client:
        reason = '프로젝트·저장소 선언은 표시만 가능합니다. 에이전트 설정에서 연결을 선택하세요.'
    elif transport == 'stdio':
        reason = 'stdio 서버는 실행하지 않습니다. 에이전트에서 직접 상태를 확인하세요.'
    elif transport == 'HTTP':
        reason = '외부 주소·인증·추가 설정은 지원하지 않습니다. 이 Mac의 기본 HTTP MCP 연결만 조회할 수 있습니다.'
    else:
        reason = 'MCP 연결 방식을 확인할 수 없습니다. 에이전트 설정을 확인하세요.'
    # Only explicitly enabled local client connections. Project manifests never grant access.
    url = mcp.endpoint(settings) if client else None
    info = path.stat()
    identity = mcp.revision([scope, str(path), name, info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns, url])
    default = settings.get('defaultMode', settings.get('default_mode'))
    version = settings.get('version')
    return dict(scope=scope, source=source, kind='MCP', name=name, state=state, modes=modes,
                declaredTools=declared_tools(settings), defaultMode=default if default in modes else None,
                version=version if isinstance(version, str) and re.fullmatch(r'v?\d+(?:\.\d+){0,3}', version) else None,
                transport=transport, endpoint=url, identity=identity, reason='승인 필요' if url else reason)


def declarations(body):
    def unique(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError('duplicate declaration')
        return result
    return json.loads(body, object_pairs_hook=unique)


def toml_names(text):
    # The system Python has no tomllib. Only read literal headers and boolean flags;
    # never derive a network approval from this partial view.
    entries = {}
    current = None
    for line in text.splitlines():
        line = line.partition('#')[0].strip()
        if line.startswith('['):
            match = re.fullmatch(r'\[mcp_servers\.([\w-]{1,96})\]', line)
            current = match[1] if match else None
            if current:
                if current in entries:
                    raise ValueError('duplicate table')
                entries[current] = {}
        elif current:
            flag = re.fullmatch(r'(enabled|disabled)\s*=\s*(true|false)', line)
            if flag:
                entries[current][flag[1]] = flag[2] == 'true'
    return entries


def shared_names(text):
    # Only recognize the fixed two-level declaration layout. Do not interpret YAML tags or aliases.
    active = False
    entries = {}
    current = None
    for line in text.splitlines():
        line = line.split('#', 1)[0].rstrip()
        if not line:
            continue
        if not line.startswith(' '):
            active = line == 'mcp:'
            current = None
        elif active and line.startswith('  ') and not line.startswith('   '):
            if not line.endswith(':') or not NAME.fullmatch(line[2:-1]):
                raise ValueError('unsupported declaration')
            current = line[2:-1]
            if current in entries:
                raise ValueError('duplicate declaration')
            entries[current] = {}
        elif current and line.startswith('    disabled:'):
            entries[current]['disabled'] = line.split(':', 1)[1].strip() != 'false'
    return entries


def client_inventory(selected=None):
    items, issues = [], []
    for scope, path in graph_clients.clients():
        paths = [path, path.with_name('.mcp.json')] if scope.startswith('OMP') else [path]
        for file in paths:
            try:
                body = document(file)
                if file.suffix == '.toml':
                    servers = toml_names(body)
                else:
                    servers = declarations(body).get('mcpServers', {})
                if not isinstance(servers, dict) or len(servers) > 256:
                    raise ValueError('format')
                for name, settings in servers.items():
                    if not NAME.fullmatch(name) or not isinstance(settings, dict):
                        raise ValueError('format')
                    item = server(scope, file.name, file, name, settings, client=True)
                    items.append(item)
                    if selected is not None:
                        selected[item['identity']] = file
            except FileNotFoundError:
                continue
            except OSError:
                issues.append(scope + ' · ' + file.name + ' · 설정 파일 읽기 권한 확인 필요')
            except (RuntimeError, ValueError, TypeError, AttributeError):
                issues.append(scope + ' · ' + file.name + ' · 설정 형식·크기·링크 확인 필요')
        if scope.startswith('OMP') or scope == 'Codex':
            sources = ('skills', 'skills/.system') if scope == 'Codex' else ('skills',)
            items.extend(skills.scan(scope, path.parent, sources, issues, selected))
        elif scope == 'Claude Code':
            items.extend(skills.scan(scope, path.parent, ('.claude/skills',), issues, selected))
    return items, issues


def inventory(roots, selected=None):
    items, issues = [], []
    for scope, root in roots:
        configs = [('.mcp.json', 'mcpServers'), ('mcp.json', 'mcpServers'), ('.vscode/mcp.json', 'servers')]
        if scope == 'agent-workbench':
            configs.append(('mcp/servers.json', 'servers'))
        if scope == 'chezmoi-dotfiles':
            configs.append(('.chezmoidata/mcp.yaml', None))
        for rel, key in configs:
            try:
                file = root / rel
                body = document(file)
                servers = shared_names(body) if key is None else declarations(body)[key]
                if not isinstance(servers, dict) or len(servers) > 256:
                    raise ValueError('invalid servers')
                for name, entry in servers.items():
                    if not NAME.fullmatch(name) or not isinstance(entry, dict):
                        issues.append(scope + ' · ' + rel + ' · 선언 확인 필요')
                        continue
                    item = server(scope, rel, file, name, entry)
                    items.append(item)
                    if selected is not None:
                        selected[item['identity']] = file
            except FileNotFoundError:
                pass
            except OSError:
                issues.append(scope + ' · ' + rel + ' · 설정 파일 읽기 권한 확인 필요')
            except (RuntimeError, ValueError, TypeError, KeyError):
                issues.append(scope + ' · ' + rel + ' · 설정 형식·크기·링크 확인 필요')
        items.extend(skills.scan(scope, root, skills.PROJECT, issues, selected))
    items.sort(key=lambda x: (x['kind'], x['name'], x['scope'], x['source']))
    return dict(items=items, issues=issues)


def catalog(args):
    actions = ('--discover', '--skill', '--reveal', '--changes', '--apply')
    action = args[0] if args and args[0] in actions else None
    selected = {} if action in ('--skill', '--reveal') else None
    identity = None
    if action == '--changes':
        args = args[1:]
    elif action:
        if len(args) < 2 or not re.fullmatch('[a-f0-9]{64}', args[1]):
            raise _Notice('항목 ID가 올바르지 않습니다. 목록에서 다시 선택하세요.')
        identity = args[1]
        args = args[2:]
    include_clients = args[:1] == ['--clients']
    if include_clients:
        args = args[1:]
    if action in ('--discover', '--changes', '--apply') and not include_clients:
        raise _Notice('에이전트 설정 읽기 승인이 필요합니다. --clients 옵션으로 목록을 다시 확인하세요.')
    if len(args) > 1:
        raise _Notice('프로젝트 경로를 하나만 지정하세요.')
    roots, missing = [], []
    folder = None
    if args:
        folder = Path(args[0])
        group = portfolio.project_group(folder)
        if not (group in portfolio.GROUPS and folder.resolve() == folder and folder.is_dir()
                and any(p == folder for _, p in portfolio.candidates([group]))):
            raise _Notice('프로젝트 경로나 접근 범위가 변경되었습니다. 프로젝트를 다시 선택하세요.')
        roots.append(('선택한 프로젝트', folder))
    if action in ('--changes', '--apply'):
        import capabilities_changes
        try:
            return capabilities_changes.manage(folder, set(graph_clients.clients()), identity)
        except capabilities_changes.ChangeError as error:
            raise _Notice(str(error)) from None
        except (OSError, RuntimeError, ValueError):
            raise _Notice('사용자 설정과 백업의 판본·권한을 확인하세요. 연결을 다시 조회하세요.') from None
    for name in ('chezmoi-dotfiles', 'agent-workbench', 'maru-workbench'):
        try:
            root = w.repo(name)
            if roots and root == roots[0][1] and args:
                roots[0] = (name, root)
            else:
                roots.append((name, root))
        except (ValueError, OSError):
            missing.append(name + ' · 연결 확인 필요')
    result = inventory(roots, selected)
    result['issues'].extend(missing)
    if include_clients:
        items, issues = client_inventory(selected)
        result['items'].extend(items)
        result['issues'].extend(issues)
    if action == '--reveal':
        if identity not in selected:
            raise _Notice('원본 위치가 변경되었습니다. 목록을 다시 확인하세요.')
        # Reveal in Finder; never let the file type choose an application or interpreter.
        if subprocess.run(['/usr/bin/open', '-R', str(selected[identity])], stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
            raise _Notice('Finder에서 원본 위치를 표시할 수 없습니다.')
        return dict(revealed=True)
    if action == '--skill':
        if identity not in selected or selected[identity].name != 'SKILL.md':
            raise _Notice('스킬이 변경되었거나 SKILL.md를 찾을 수 없습니다. 읽기 권한과 목록을 다시 확인하세요.')
        try:
            return skills.details(selected[identity])
        except TimeoutError:
            raise _Notice('스킬 읽기 시간이 초과되었습니다. 잠시 후 다시 시도하세요.') from None
        except OSError:
            raise _Notice('스킬을 읽을 수 없습니다. SKILL.md와 스크립트 폴더의 읽기 권한을 확인하세요.') from None
        except (RuntimeError, ValueError):
            raise _Notice('SKILL.md의 UTF-8 인코딩과 크기(최대 256KB), 링크 여부를 확인하세요.') from None
    if action == '--discover':
        matches = [item for item in result['items'] if item['identity'] == identity]
        if len(matches) != 1:
            raise _Notice('MCP 설정이 변경되었거나 읽을 수 없습니다. 설정 파일과 목록을 다시 확인한 뒤 승인하세요.')
        item = matches[0]
        if item['kind'] != 'MCP':
            raise _Notice('스킬은 MCP 목록을 조회할 수 없습니다. MCP 서버를 선택하세요.')
        if not item['endpoint']:
            raise _Notice(item['reason'])
        import local_ai
        try:
            local_ai.require_online(direct=True)
        except (OSError, RuntimeError, ValueError, KeyError, TypeError, AttributeError):
            raise _Notice('기기 오프라인 모드 또는 개발환경 프로필 제한으로 연결할 수 없습니다.') from None
        response = mcp.discover(item['endpoint'])
        if not any(row['identity'] == identity for row in client_inventory()[0]):
            raise _Notice('조회 중 MCP 설정이 변경되어 결과를 폐기했습니다. 목록을 다시 확인하세요.')
        return response
    return result


def timeout(signum, frame):
    raise _Deadline()


def main(args):
    try:
        discover = args[:1] == ['--discover']
        if discover:
            previous = signal.signal(signal.SIGALRM, timeout)
            signal.alarm(15)
        try:
            output = json.dumps(catalog(args))
        finally:
            if discover:
                signal.alarm(0)
                signal.signal(signal.SIGALRM, previous)
        print(output)
        return 0
    except _Notice as error:
        message = str(error)
    except (_Deadline, TimeoutError):
        message = '조회 시간이 초과되었습니다. 연결 상태를 확인하고 다시 시도하세요.'
    except OSError:
        message = '설정 파일과 프로젝트 폴더의 읽기 권한을 확인하세요.'
    except (ValueError, RuntimeError):
        message = '저장소 연결과 프로젝트 범위를 확인하세요.'
    print('도구와 스킬: ' + message, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
