"""Inventory only known skill roots. Body reads require an explicit revision-bound selection."""
from itertools import islice
import os
from pathlib import Path
import re
import shutil
import stat

from capabilities_mcp import display, revision

NAME = re.compile(r'[\w.-]{1,96}')
LIMIT = 256 * 1024
PROJECT = ('.agents/skills', '.claude/skills', '.omp/skills', '.codex/skills')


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


def resolve(path, folders):
    # Resolve only direct aliases between known skill directories, never arbitrary realpaths.
    for _ in range(8):
        if path.parent not in folders or not NAME.fullmatch(path.name) or path.name in ('.', '..'):
            raise ValueError('scope')
        if not path.is_symlink():
            return path
        path = Path(os.path.normpath(path.parent / os.readlink(path)))
    raise ValueError('cycle')


def scan(scope, root, sources, issues, selected):
    folders = {root / source for source in sources}
    entries = {}
    for source in sources:
        folder = root / source
        label = scope + ' · ' + source
        try:
            if folder.parent.resolve() != folder.parent:
                raise ValueError('link')
            if folder.is_symlink():
                folder = Path(os.path.normpath(folder.parent / os.readlink(folder)))
                if folder not in folders or folder.resolve() != folder:
                    raise ValueError('link')
            for index, child in enumerate(islice(folder.iterdir(), 257)):
                if index == 256:
                    issues.append(label + ' · 처음 256개만 확인')
                    break
                if not NAME.fullmatch(child.name) or child.name == '.system':
                    continue
                try:
                    target = resolve(child, folders)
                    if target.parent.resolve() != target.parent or not target.is_dir():
                        if child.is_symlink():
                            raise ValueError('link')
                        continue
                    file = target / 'SKILL.md'
                    if file.is_symlink():
                        dest = Path(os.path.normpath(target / os.readlink(file)))
                        if dest.name != 'SKILL.md' or dest.parent.parent not in folders or dest.parent.resolve() != dest.parent:
                            raise ValueError('link')
                        file = dest
                    info = file.lstat()
                    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= LIMIT:
                        raise ValueError('size')
                    key = (info.st_dev, info.st_ino)
                    alias = source + '/' + child.name
                    if key in entries:
                        entries[key]['aliases'].append(alias)
                        continue
                    relative = str(file.parent.relative_to(root))
                    identity = revision([scope, str(root), relative, key, info.st_size, info.st_mtime_ns, info.st_ctime_ns])
                    entries[key] = dict(scope=scope, source=relative, kind='스킬', name=file.parent.name,
                                        state='파일 확인', modes=[], aliases=[alias], identity=identity)
                    if selected is not None:
                        selected[identity] = file
                except (OSError, RuntimeError, ValueError):
                    issues.append(label + ' · ' + child.name + ' · 링크·크기·파일 확인 필요')
        except FileNotFoundError:
            pass
        except (OSError, RuntimeError, ValueError):
            issues.append(label + ' · 접근 제한')
    return list(entries.values())


def details(path):
    text = document(path)
    # Only literal single-line fields. Do not evaluate YAML, markdown links, scripts or examples.
    lines = text.splitlines()
    fields = {}
    if lines[:1] == ['---'] and '---' in lines[1:129]:
        for line in lines[1:lines.index('---', 1)]:
            key, sep, value = line.partition(':')
            value = value.strip().strip("'\"")
            if sep and value and not value.startswith(('!', '&', '*', '>', '|')):
                if key in ('description', 'compatibility'):
                    fields[key] = display(value)
                elif key == 'name' and NAME.fullmatch(value) and display(value):
                    fields[key] = value
                elif key in ('allowed-tools', 'packages', 'mcp'):
                    names = [n.strip("'\"") for n in re.split(r'[,\s]+', value.strip('[]'))]
                    # Never salvage values out of malformed assignments, mappings or example commands.
                    if 0 < len(names) <= 24 and all(NAME.fullmatch(n) and display(n) for n in names):
                        fields[key] = ', '.join(dict.fromkeys(names))
    packages = fields.get('packages', '')
    executables = {name: bool(shutil.which(name)) for name in packages.split(', ')} if packages else {}
    scripts = []
    for folder in (path.parent, path.parent / 'scripts'):
        if folder.is_symlink() or not folder.is_dir():
            continue
        for file in islice(folder.iterdir(), 128):
            if (NAME.fullmatch(file.name) and not file.is_symlink() and file.is_file() and
                    (folder != path.parent or file.suffix in ('.py', '.sh', '.js', '.ts', '.rb', '.pl'))):
                scripts.append(str(file.relative_to(path.parent)))
    return dict(fields=fields, scripts=sorted(scripts), executables=executables, revision=revision(text))
