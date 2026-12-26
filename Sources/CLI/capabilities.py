"""Read declaration names only. Never execute tools or propagate server environments."""
from itertools import islice
import json
import os
from pathlib import Path
import re
import stat
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import graph_clients
import portfolio
import workbench as w

NAME = re.compile(r'[\w.-]{1,96}')
LIMIT = 256 * 1024


def document(path):
    if path.resolve() != path:
        raise ValueError('link')
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > LIMIT:
            raise ValueError('size')
        data = stream.read(LIMIT + 1)
        if len(data) > LIMIT:
            raise ValueError('size')
        return data.decode('utf-8')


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
            entries[current] = {}
        elif current and line.startswith('    disabled:'):
            entries[current]['disabled'] = line.split(':', 1)[1].strip() != 'false'
    return entries


def client_inventory():
    items, issues = [], []
    for scope, path in graph_clients.clients():
        paths = [path, path.with_name('.mcp.json')] if scope.startswith('OMP') else [path]
        for file in paths:
            try:
                body = document(file)
                if file.suffix == '.toml':
                    # Read explicit table headers only; never parse values or execute a client.
                    servers = {name: {} for name in re.findall(r'(?m)^\[mcp_servers\.([\w-]{1,96})\]\s*$', body)}
                else:
                    servers = json.loads(body).get('mcpServers', {})
                if not isinstance(servers, dict) or len(servers) > 256:
                    raise ValueError('format')
                for name, settings in servers.items():
                    if not NAME.fullmatch(name) or not isinstance(settings, dict):
                        raise ValueError('format')
                    disabled = settings.get('disabled') is True or settings.get('enabled') is False
                    items.append(dict(scope=scope, source=file.name, kind='MCP', name=name,
                                      state='비활성' if disabled else '설정됨', modes=[]))
            except FileNotFoundError:
                continue
            except (OSError, RuntimeError, ValueError, TypeError, AttributeError):
                issues.append(scope + ' · ' + file.name + ' · 읽기 제한 또는 미지원 형식')
        if scope.startswith('OMP'):
            found = inventory([(scope, path.parent)], skills_only=True)
            items.extend(found['items'])
            issues.extend(found['issues'])
    return items, issues


def inventory(roots, skills_only=False):
    items, issues = [], []
    for scope, root in roots:
        configs = [('.mcp.json', 'mcpServers'), ('mcp.json', 'mcpServers'), ('.vscode/mcp.json', 'servers')]
        if scope == 'agent-workbench':
            configs.append(('mcp/servers.json', 'servers'))
        if scope == 'chezmoi-dotfiles':
            configs.append(('.chezmoidata/mcp.yaml', None))
        for rel, key in ([] if skills_only else configs):
            try:
                body = document(root / rel)
                servers = shared_names(body) if key is None else json.loads(body)[key]
                if not isinstance(servers, dict) or len(servers) > 256:
                    raise ValueError('invalid servers')
                for name, entry in servers.items():
                    if not NAME.fullmatch(name) or not isinstance(entry, dict):
                        issues.append(scope + ' · ' + rel + ' · 선언 확인 필요')
                        continue
                    disabled = entry.get('disabled') is True or entry.get('enabled') is False
                    modes = entry.get('modes', {})
                    modes = [x for x in modes if NAME.fullmatch(x)] if isinstance(modes, dict) else []
                    items.append(dict(scope=scope, source=rel, kind='MCP', name=name,
                                      state='비활성' if disabled else '선언됨', modes=sorted(modes)))
            except FileNotFoundError:
                pass
            except (OSError, RuntimeError, ValueError, TypeError, KeyError):
                issues.append(scope + ' · ' + rel + ' · 읽기 제한 또는 미지원 형식')
        for rel in (('skills',) if skills_only else ('.agents/skills', '.claude/skills', '.omp/skills', '.codex/skills')):
            folder = root / rel
            try:
                if folder.resolve() != folder:
                    raise ValueError('link')
                for index, child in enumerate(islice(folder.iterdir(), 257)):
                    if index == 256:
                        issues.append(scope + ' · ' + rel + ' · 처음 256개만 확인')
                        break
                    if not NAME.fullmatch(child.name) or child.is_symlink() or not child.is_dir():
                        continue
                    file = child / 'SKILL.md'
                    if file.is_file() and not file.is_symlink() and 0 < file.stat().st_size <= LIMIT:
                        items.append(dict(scope=scope, source=rel, kind='스킬', name=child.name,
                                          state='파일 확인', modes=[]))
            except FileNotFoundError:
                pass
            except (OSError, ValueError, RuntimeError):
                issues.append(scope + ' · ' + rel + ' · 접근 제한')
    items.sort(key=lambda x: (x['kind'], x['name'], x['scope'], x['source']))
    return dict(items=items, issues=issues)


def catalog(args):
    include_clients = args[:1] == ['--clients']
    if include_clients:
        args = args[1:]
    w.require(len(args) <= 1, '프로젝트 경로를 확인하세요.')
    roots, missing = [], []
    if args:
        folder = Path(args[0])
        group = portfolio.project_group(folder)
        w.require(group in portfolio.GROUPS and folder.resolve() == folder and folder.is_dir()
                  and any(p == folder for _, p in portfolio.candidates([group])), '프로젝트를 다시 선택하세요.')
        roots.append(('선택한 프로젝트', folder))
    for name in ('chezmoi-dotfiles', 'agent-workbench', 'maru-workbench'):
        try:
            root = w.repo(name)
            if roots and root == roots[0][1] and args:
                roots[0] = (name, root)
            else:
                roots.append((name, root))
        except (ValueError, OSError):
            missing.append(name + ' · 연결 확인 필요')
    result = inventory(roots)
    result['issues'].extend(missing)
    if include_clients:
        items, issues = client_inventory()
        result['items'].extend(items)
        result['issues'].extend(issues)
    return result


if __name__ == '__main__':
    try:
        print(json.dumps(catalog(sys.argv[1:])))
    except (OSError, ValueError, RuntimeError):
        sys.exit('저장소 연결과 프로젝트 범위를 확인하세요.')
