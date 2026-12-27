"""Read-only inventory and approval inputs for the bundled Python unittest adapter."""
import configparser
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import uuid

if sys.version_info >= (3, 11):
    import tomllib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_modules import EXAMPLES, MANIFESTS, MAX_DEPTH, MAX_FILES, SKIP, python_package_tests, python_test_file
from project_versions import compare
from sheet_common import BASE, SheetError, now


_MODULES = MANIFESTS | {'setup.cfg'}
_MARKERS = _MODULES | {'.git'}
_DECLARATIONS = ('pyproject.toml', '.python-version', 'setup.cfg', 'Pipfile')
_MAX_PATH = 1024
_MAX_CANDIDATES = 192  # Also bounds the encoded response, including escaped UTF-8 paths.
_MAX_DECLARATION = 256 * 1024
_MAX_INPUT = 128 * 1024 * 1024
_READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK


class _Limit(Exception):
    pass


def _check(key, source, state='met', reason=None):
    return dict(key=key, required=True, state=state, source=str(source), reasonCode=reason)


def _physical(info):
    return info.st_dev, info.st_ino, getattr(info, 'st_birthtime_ns', getattr(info, 'st_birthtime', None))


def _stamp(info):
    return _physical(info), info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def _encode(value):
    return json.dumps(value, separators=(',', ':'), ensure_ascii=False).encode()


def _identifier(parent, path, info):
    digest = hashlib.sha256(_encode([parent, str(path), _physical(info)])).digest()
    return str(uuid.UUID(bytes=digest[:16], version=4))


def _safe(text):
    return isinstance(text, str) and text.isprintable() and len(text.encode()) <= _MAX_PATH


def _excluded(name):
    return name.startswith('.') or name in SKIP or name.lower() in EXAMPLES


def _stat(fd, name):
    return os.stat(name, dir_fd=fd, follow_symlinks=False)


@contextmanager
def _directory(path, parent=None, module=False):
    # Even intermediate components must not redirect us outside the chosen tree.
    fd = os.open('/' if parent is None else '.', _READ | os.O_DIRECTORY, dir_fd=parent)
    try:
        for part in path.parts[1:] if parent is None else path.parts:
            child = os.open(part, _READ | os.O_DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
            if module:
                try:
                    _stat(fd, '.git')
                except FileNotFoundError:
                    continue
                raise SheetError('OUT_OF_SCOPE')  # Another checkout is a different project.
        yield fd
    finally:
        os.close(fd)


@contextmanager
def _target(project_path, module_path):
    if not (_safe(project_path) and _safe(module_path)):
        raise SheetError('OUT_OF_SCOPE')
    project, module = Path(project_path), Path(module_path)
    if (project.anchor != '/' or '..' in project.parts or str(project) != project_path
            or module.is_absolute() or str(module) != module_path or any(map(_excluded, module.parts))
            or not _safe(str(project / module))):
        raise SheetError('OUT_OF_SCOPE')
    try:
        with _directory(project) as root, _directory(module, root, module=True) as fd:
            pid = _identifier(None, project, os.fstat(root))
            yield fd, pid, _identifier(pid, module, os.fstat(fd))
    except OSError as error:
        raise SheetError('ACCESS_DENIED' if isinstance(error, PermissionError) else 'OUT_OF_SCOPE') from None


def identity(project_path: str, module_path: str) -> tuple[str, str]:
    with _target(project_path, module_path) as (_, pid, mid):
        return pid, mid


def _read(fd, name, info, limit, capture=False):
    """Read only a bounded regular file. Never open a known device or block on a FIFO."""
    if not stat.S_ISREG(info.st_mode):
        raise OSError
    if info.st_size > limit:
        raise _Limit
    digest = hashlib.sha256()
    data = bytearray() if capture else None
    with os.fdopen(os.open(name, _READ, dir_fd=fd), 'rb') as stream:
        if _stamp(os.fstat(stream.fileno())) != _stamp(info):
            raise SheetError('TARGET_CHANGED')
        remaining = info.st_size
        while remaining:
            block = stream.read(min(remaining, 131072))
            if not block:
                raise SheetError('TARGET_CHANGED')
            digest.update(block)
            if capture:
                data.extend(block)
            remaining -= len(block)
        if _stamp(os.fstat(stream.fileno())) != _stamp(info) or _stamp(_stat(fd, name)) != _stamp(info):
            raise SheetError('TARGET_CHANGED')
    return digest.digest(), data


def _branch(root_fd, root, folder, fd):
    def line(directory, name):
        _, data = _read(directory, name, _stat(directory, name), 2048, True)
        return data.decode().removesuffix('\n')

    try:
        if stat.S_ISDIR(_stat(fd, '.git').st_mode):
            with _directory(Path('.git'), fd) as git:
                head = line(git, 'HEAD')
        else:
            pointer = line(fd, '.git')
            if not pointer.startswith('gitdir: '):
                return None
            admin = Path(os.path.normpath(folder / pointer[8:]))
            if (root not in admin.parents or admin.parent.parts[-2:] != ('.git', 'worktrees')
                    or not _safe(str(admin))):
                return None
            with _directory(admin.relative_to(root), root_fd) as git:
                if os.path.normpath(admin / line(git, 'gitdir')) != str(folder / '.git'):
                    return None
                head = line(git, 'HEAD')
        if head.startswith('ref: refs/heads/'):
            branch = head.removeprefix('ref: refs/heads/')
            if (len(branch.encode()) <= 255 and re.fullmatch(r'[\w./+-]+', branch)
                    and '..' not in branch and not branch.endswith('.')
                    and all(p and not p.startswith('.') and not p.endswith('.lock') for p in branch.split('/'))):
                return branch
    except (OSError, ValueError, _Limit, SheetError):
        pass  # Branches are hints, never evidence for an approval.
    return None


def _folders(root, base, issue, inventory=False):
    """Yield one opened directory at a time. A nested manifest owns its entire subtree."""
    remaining = MAX_FILES

    def visit(fd, rel):
        nonlocal remaining
        names = []
        with os.scandir(fd) as entries:
            for entry in entries:
                if not remaining:
                    raise _Limit
                remaining -= 1
                names.append(entry.name)
        markers = _MARKERS.intersection(names)
        if not inventory and rel.parts and markers:
            for name in markers:
                mode = _stat(fd, name).st_mode
                if not (stat.S_ISREG(mode) or (name == '.git' and stat.S_ISDIR(mode))):
                    issue(rel / name, 'OUT_OF_SCOPE')
            yield fd, rel, {}, markers
            return
        files, children = {}, []
        for name in sorted(names, key=os.fsencode):
            if not _safe(str(base / rel / name)):
                issue(rel, 'OUT_OF_SCOPE')
                continue
            try:
                info = _stat(fd, name)
            except OSError:
                issue(rel / name, 'ACCESS_DENIED')
                continue
            if stat.S_ISDIR(info.st_mode) and name not in _MODULES:
                if not _excluded(name):
                    children.append(name)
            elif stat.S_ISREG(info.st_mode):
                if name != '.git':
                    files[name] = info
            else:
                issue(rel / name, 'OUT_OF_SCOPE' if stat.S_ISLNK(info.st_mode) else 'UNSUPPORTED_SCOPE')
        yield fd, rel, files, markers
        for name in children:
            if len(rel.parts) >= MAX_DEPTH:
                issue(rel / name, 'SCAN_INCOMPLETE')
                continue
            try:
                with _directory(Path(name), fd) as child:
                    yield from visit(child, rel / name)
            except OSError:
                issue(rel / name, 'ACCESS_DENIED')

    try:
        yield from visit(root, Path('.'))
    except _Limit:
        issue(Path('.'), 'SCAN_INCOMPLETE')
    except OSError:
        issue(Path('.'), 'ACCESS_DENIED')


def inventory(root: str) -> dict:
    candidates, issues, owners = {}, [], {}

    def issue(source, reason):
        if len(issues) < 16:
            state = 'mismatch' if reason in ('OUT_OF_SCOPE', 'UNSUPPORTED_SCOPE') else 'unknown'
            issues.append(_check('scope', source, state, reason))

    with _target(root, '.') as (root_fd, root_id, _):
        base = Path(root)
        for fd, rel, files, markers in _folders(root_fd, base, issue, inventory=True):
            if not rel.parts or '.git' in markers:
                path = base / rel
                pid = root_id if not rel.parts else _identifier(None, path, os.fstat(fd))
                branch = _branch(root_fd, base, path, fd) if '.git' in markers else None
            else:
                owner = owners[rel.parent]
                path, pid, branch = owner['projectPath'], owner['projectId'], owner['branch']
            if not rel.parts or markers:
                module = (base / rel).relative_to(path)
                owner = dict(projectPath=str(path), projectId=pid, branch=branch,
                             modulePath=str(module), moduleId=_identifier(pid, module, os.fstat(fd)))
            owners[rel] = owner
            if markers or any(name.endswith('.py') and not name.startswith('.') for name in files):
                if owner['moduleId'] not in candidates and len(candidates) == _MAX_CANDIDATES:
                    issue(rel, 'SCAN_INCOMPLETE')
                    break
                candidates[owner['moduleId']] = owner
    return dict(observedAt=now(), complete=not issues, candidates=list(candidates.values()), issues=issues)


def _literal_tables(text):
    # Apple's Python 3.9 has no tomllib. Only accept unambiguous literal assignments.
    table = ''
    result = {'': {}}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        header = re.fullmatch(r'\[([\w.-]+)\]\s*(?:#.*)?', line)
        if header and header[1] not in result:
            table = header[1]
            result[table] = {}
            continue
        pair = re.fullmatch(r'''([\w-]+)\s*=\s*(?:"([^"\\]*)"|'([^']*)'|(true|false|[0-9]+|\[[^\[\]]*\]))\s*(?:#.*)?''', line)
        if not pair or pair[1] in result[table]:
            raise ValueError
        result[table][pair[1]] = pair[2] if pair[2] is not None else pair[3]
    return result


def _constraints(name, data):
    text = data.decode('utf-8-sig')
    if name == '.python-version':
        return [text.strip()]
    if name == 'setup.cfg':
        config = configparser.ConfigParser(interpolation=None)
        config.read_string(text)
        return [config['options']['python_requires']] if config.has_option('options', 'python_requires') else []
    fields = (('requires', 'python_version'), ('requires', 'python_full_version')) if name == 'Pipfile' else (
        ('project', 'requires-python'), ('tool.poetry.dependencies', 'python'))
    tables = tomllib.loads(text) if sys.version_info >= (3, 11) else _literal_tables(text)
    result = []
    for table, key in fields:
        values = tables
        for part in table.split('.') if sys.version_info >= (3, 11) else (table,):
            if not isinstance(values, dict):
                raise ValueError
            values = values.get(part, {})
        if not isinstance(values, dict):
            raise ValueError
        if key in values:
            if not isinstance(values[key], str):
                raise ValueError
            result.append(values[key])
    return result


def _command(project_path, module_path):
    return dict(argv=[str(Path(sys.executable).resolve()), '-I', '-S', '-B', '-X', 'pycache_prefix=/dev/null',
                      str(BASE / 'sheet_unittest.py')], cwd=str(Path(project_path) / module_path),
                scope=dict(modulePath=module_path, patterns=['test*.py', '*_test.py']))


def command(project_path: str, module_path: str) -> dict:
    identity(project_path, module_path)
    return _command(project_path, module_path)


def _runtime(project_path, module_path, digest):
    try:
        if not sys.executable or not os.path.isabs(sys.executable):
            raise FileNotFoundError
        invocation = _command(project_path, module_path)
        executable = invocation['argv'][0]
        digest.update(_encode([invocation, sys.version]))
        if not os.access(executable, os.X_OK):
            os.stat(executable)  # Distinguish a missing runtime from denied access.
            raise PermissionError
        for path in (executable, BASE / 'sheet_unittest.py', BASE / 'sheet_common.py',
                     BASE / 'project_unittest.py', BASE / 'project_modules.py'):
            info = _stat(None, path)
            content, _ = _read(None, path, info, _MAX_INPUT)
            digest.update(_encode([str(path), _physical(info), info.st_mode]))
            digest.update(content)
    except FileNotFoundError:
        return _check('runtime', 'python3', 'missing', 'RUNTIME_MISSING')
    except (OSError, RuntimeError):
        return _check('runtime', 'python3', 'unknown', 'ACCESS_DENIED')
    except _Limit:
        return _check('runtime', 'python3', 'unknown', 'SCAN_INCOMPLETE')
    return _check('runtime', 'python3')


def _declaration(declarations, source, runtime, incomplete):
    version = '.'.join(map(str, sys.version_info[:3]))
    for name in _DECLARATIONS:
        if name not in declarations:
            continue
        try:
            constraints = _constraints(name, declarations[name])
            state = compare(version, constraints, 'python')
        except (ValueError, configparser.Error, RecursionError):
            state = 'unknown'
        if state in ('conflict', 'unknown'):
            return _check('declaration', name, 'mismatch', 'INVALID_DECLARATION')
        if state == 'different' and runtime['state'] == 'met':
            runtime.update(state='mismatch', reasonCode='RUNTIME_MISMATCH')
            source = name
    if source:
        return _check('declaration', source)
    if incomplete:
        return _check('declaration', '.', 'unknown', 'SCAN_INCOMPLETE')
    return _check('declaration', '.', 'missing', 'UNSUPPORTED_SCOPE')


def prepare(project_path: str, module_path: str, selection_id: str) -> dict:
    scope = _check('scope', '.')
    declaration_issue = None

    def issue(source, reason):
        nonlocal declaration_issue
        state = 'mismatch' if reason in ('OUT_OF_SCOPE', 'UNSUPPORTED_SCOPE') else 'unknown'
        if str(source) in _DECLARATIONS:
            declaration_issue = _check('declaration', source, state, reason)
        if scope['state'] == 'met' or (scope['state'] == 'unknown' and state == 'mismatch'):
            scope.update(source=str(source), state=state, reasonCode=reason)

    with _target(project_path, module_path) as (root, pid, mid):
        digest = hashlib.sha256(_encode(['sheet.inspect/1', pid, mid]))
        runtime = _runtime(project_path, module_path, digest)
        remaining = _MAX_INPUT
        declarations, observed = {}, {}
        source = test = empty_test = None
        base = Path(project_path) / module_path
        for fd, rel, files, markers in _folders(root, base, issue):
            if not rel.parts:
                if module_path != '.' and not markers:
                    raise SheetError('OUT_OF_SCOPE')
                source = next((name for name in (*_DECLARATIONS, 'setup.py', 'requirements.txt') if name in files), None)
            info = os.fstat(fd)
            observed[rel] = (_stamp(info), files)
            if rel.parts and markers:
                continue
            digest.update(_encode([str(rel), _physical(info), info.st_mode]))
            for name, info in files.items():
                path = rel / name
                declaration = not rel.parts and name in _DECLARATIONS
                package = name == '__init__.py' and not test
                try:
                    limit = min(_MAX_DECLARATION, remaining) if declaration or package else remaining
                    content, data = _read(fd, name, info, limit, declaration or package)
                except _Limit:
                    issue(path, 'SCAN_INCOMPLETE')
                    continue
                except OSError:
                    issue(path, 'ACCESS_DENIED')
                    continue
                remaining -= info.st_size
                digest.update(_encode([str(path), _physical(info), info.st_mode]))
                digest.update(content)
                if declaration:
                    declarations[name] = data
                if not name.startswith('.') and name.endswith('.py'):
                    source = source or path
                    if not test and (python_test_file(name) or (package and python_package_tests(data))):
                        if info.st_size:
                            test = path
                        else:
                            empty_test = empty_test or path
        # A later file may have changed an earlier observation. Recheck through directory
        # handles, including the original name, before publishing a usable revision.
        if scope['state'] == 'met':
            for rel, (stamp, files) in observed.items():
                with _directory(rel, root) as fd:
                    if (_stamp(os.fstat(fd)) != stamp or any(_stamp(_stat(fd, n)) != _stamp(s) for n, s in files.items())):
                        raise SheetError('TARGET_CHANGED')
        if identity(project_path, module_path) != (pid, mid):
            raise SheetError('TARGET_CHANGED')
    incomplete = scope['state'] != 'met'
    declaration = _declaration(declarations, source, runtime, incomplete)
    if declaration_issue and declaration['state'] != 'mismatch':
        declaration = declaration_issue
    if incomplete:
        tests = _check('tests', scope['source'], 'unknown', 'TEST_SCOPE_UNKNOWN')
    elif test or empty_test:
        tests = _check('tests', test or empty_test)
    else:
        tests = _check('tests', '.', 'missing', 'UNSUPPORTED_SCOPE')
    checks = [_check('identity', '.'), scope, declaration, runtime, tests]
    states = {item['state'] for item in checks if item['required']}
    readiness = 'blocked' if states & {'missing', 'mismatch'} else 'error' if 'unknown' in states else 'ready'
    return dict(selectionId=selection_id, projectId=pid, moduleId=mid, observedAt=now(), readiness=readiness,
                targetRevision='sha256:' + digest.hexdigest() if readiness == 'ready' else None,
                checks=checks, latestRunId=None)
