"""Bounded, read-only repository discovery. Never evaluate workspace patterns or manifests."""
import ast
from collections import deque
from dataclasses import dataclass, field
from fnmatch import fnmatchcase
import os
from pathlib import Path
import re


SKIP = set('node_modules vendor vendors third_party third-party Pods Carthage DerivedData build dist out target bin obj coverage generated __pycache__ venv env cache .cache .build'.split())
EXAMPLES = set('example examples samples sample fixtures __fixtures__ demo demos'.split())
MANIFESTS = set('''Package.swift Podfile pom.xml build.gradle build.gradle.kts build.sbt settings.gradle settings.gradle.kts
package.json deno.json pyproject.toml requirements.txt setup.py Pipfile environment.yml tox.ini go.mod go.work Cargo.toml
CMakeLists.txt meson.build configure.ac Gemfile composer.json pubspec.yaml platformio.ini west.yml prj.conf
mix.exs rebar.config renv.lock Project.toml build.zig WORKSPACE WORKSPACE.bazel MODULE.bazel flake.nix
Chart.yaml dbt_project.yml Dockerfile Makefile Taskfile.yml justfile ansible.cfg mkdocs.yml pnpm-workspace.yaml
CMakePresets.json global.json environment.yaml .nvmrc .node-version .java-version .python-version .ruby-version
.php-version .swift-version .go-version .tool-versions .mise.toml mise.toml .terraform-version rust-toolchain.toml'''.split())
PROJECTS = ('.csproj','.vbproj','.fsproj','.sln','.slnx','.gemspec','.rockspec')
LOCKS = set('''Package.resolved Gemfile.lock pubspec.lock composer.lock Cargo.lock go.sum go.work.sum packages.lock.json
package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb uv.lock poetry.lock Pipfile.lock
renv.lock Manifest.toml flake.lock .terraform.lock.hcl Podfile.lock gradle.lockfile'''.split())
SOURCE = set('''.java .kt .kts .scala .swift .m .mm .js .jsx .ts .tsx .vue .mjs .cjs .py .go .rs .cs .fs .vb
.c .cpp .cc .cxx .h .hpp .rb .php .dart .ino .ps1 .psm1 .sh .bash .zsh .md .rst .sql .ipynb .tf .tfvars
.ex .exs .erl .lua .R .r .jl .zig .bzl .nix .jar .gemspec .rockspec'''.split())
# Include test helpers and runner configuration even after a language was detected.
INPUTS = SOURCE | set('.cts .mts .groovy .gradle .mk .cmake .json .toml .yaml .yml .ini .cfg .xml .properties'.split())
TEST_DIRS = {'test','tests','__tests__','spec','specs','testdata','fixtures'}
MAX_FILES, MAX_DEPTH, MAX_MODULES = 20000, 12, 64


@dataclass
class Module:
    path: Path
    files: set = field(default_factory=set)
    sources: dict = field(default_factory=dict)
    xcode: str = ''
    python_test: str = ''
    python_tree: bool = False
    partial: set = field(default_factory=set)
    optional: bool = False
    jars: dict = field(default_factory=dict)
    package: str = ''
    dependencies: set = field(default_factory=set)


def python_test_file(name):
    return name.endswith('.py') and (name.startswith('test') or name.endswith('_test.py'))


def python_test_tree(root, folder):
    return root.name == 'tests' or folder.is_relative_to(root/'tests')


def python_package_tests(source):
    """Look for a package's own tests or exported hook without importing it."""
    if b'load_tests' not in source and b'TestCase' not in source:
        return False
    try:
        body = ast.parse(source.decode('utf-8-sig')).body
    except (SyntaxError, ValueError, RecursionError):
        return False
    bases = {'TestCase', 'IsolatedAsyncioTestCase'}
    for node in body:
        if isinstance(node, ast.FunctionDef) and node.name == 'load_tests':
            return True
        if isinstance(node, ast.ImportFrom):
            for alias in node.names:
                name = alias.asname or alias.name
                if name == 'load_tests':
                    return True
                if alias.name in bases:
                    bases.add(name)
        if isinstance(node, ast.ClassDef):
            for base in node.bases:
                if ((isinstance(base, ast.Name) and base.id in bases)
                        or (isinstance(base, ast.Attribute) and base.attr in bases)):
                    return True
    return False


def _python_test_package(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as stream:
            return python_package_tests(stream.read(524288))
    except OSError:
        return False


def _source(path, ext):
    if ext and ext not in SOURCE:
        return ''
    try:
        with path.open('rb') as stream:
            sample = stream.read(512)
    except OSError:
        return ''
    if b'\0' in sample:
        return ''
    if ext == '.ts' and re.search(br'<(?:\?xml|!DOCTYPE\s+TS|TS\b)', sample):
        return ''
    if b'Code generated' in sample and b'DO NOT EDIT' in sample:
        return ''
    if not ext:
        if re.match(br'^#![^\n]*\b(?:ba|z|k|da)?sh\b',sample):
            return '.sh'
        if re.match(br'^#![^\n]*\bpython[0-9.]*\b',sample):
            return '.py'
    return ext


def discover(root, digest):
    """Assign each source to the closest manifest. Do not descend into other worktrees."""
    base = Module(root)
    modules = [base]
    pending = deque([(root,base,0)])
    budget = MAX_FILES
    while pending:
        folder, owner, depth = pending.popleft()
        if depth and os.path.lexists(folder/'.git'):
            continue
        files, children, xcode = set(), [], ''
        in_tests = any(part.lower() in TEST_DIRS for part in folder.relative_to(root).parts)
        try:
            with os.scandir(folder) as entries:
                for entry in entries:
                    if budget <= 0:
                        base.partial.add('.')
                        pending.clear()
                        break
                    budget -= 1
                    name = entry.name
                    if not name.isprintable() or entry.is_symlink():
                        if in_tests or name.lower() in TEST_DIRS or python_test_file(name):
                            owner.partial.add(str(folder.relative_to(owner.path)))
                        continue
                    if entry.is_file(follow_symlinks=False):
                        files.add(name)
                    elif entry.is_dir(follow_symlinks=False):
                        if name.endswith(('.xcodeproj','.xcworkspace')):
                            xcode = min(xcode,name) if xcode else name
                        elif name not in SKIP and not name.startswith('.'):
                            children.append(name)
        except OSError:
            owner.partial.add(str(folder.relative_to(owner.path)))
            continue
        # A solution owns its nested project targets, unless they also declare a separate build.
        dotnet = any(n.endswith(PROJECTS) for n in files) and not any(n.endswith(('.sln','.slnx')) for n in owner.files)
        if depth and (files & MANIFESTS or xcode or dotnet or folder.name.lower() in EXAMPLES):
            if len(modules) >= MAX_MODULES:
                base.partial.add('.')
                continue
            # A manifest changes the approval owner, not the surrounding tests/ scope.
            owner = Module(folder,optional=owner.optional or folder.name.lower() in EXAMPLES,
                           python_tree=owner.python_tree or python_test_tree(owner.path,folder))
            modules.append(owner)
        if folder == owner.path:
            owner.files, owner.xcode = files, xcode
        for name in sorted(files):
            path = folder/name
            ext = path.suffix
            if in_tests or not ext or ext in INPUTS or name in LOCKS or ext == '.lock':
                # Use the bounded scan, not another walk or a read of every source file.
                # ctime also changes on in-place edits that restore size and mtime.
                info = path.lstat()
                digest.update(os.fsencode(path)+f'\0{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}\0'.encode())
                if (not owner.python_test and ext == '.py' and info.st_size and not name.startswith('.')
                        and (folder == owner.path or owner.python_tree or python_test_tree(owner.path, folder))
                        and (python_test_file(name) or
                             (name == '__init__.py' and _python_test_package(path)))):
                    owner.python_test = str(path.relative_to(owner.path))
            if ext=='.jar':
                jar = re.fullmatch(r'(.+?)-([0-9]+(?:\.[0-9]+)+)(?:[.-][\w.]+)?\.jar',name)
                if jar:
                    owner.jars.setdefault(jar[1],set()).add(jar[2])
                continue
            if ext in owner.sources or name.startswith('.') or name in MANIFESTS or name in LOCKS:
                continue
            if ext in ('.js','.jsx','.mjs','.cjs') and 'Sources' in folder.relative_to(owner.path).parts:
                continue  # Bundled web assets are not evidence that a Node installation is required.
            kind = ext if ext in PROJECTS else _source(path,ext)
            if kind:
                owner.sources.setdefault(kind,str(path.relative_to(owner.path)))
        if children and depth >= MAX_DEPTH:
            owner.partial.add(str(folder.relative_to(owner.path)))
        elif budget:
            pending.extend((folder/name,owner,depth+1) for name in sorted(children))
    return modules


def workspace_patterns(package, yaml):
    """Only match paths already discovered inside the worktree; never glob the filesystem."""
    entries = package.get('workspaces',[])
    if isinstance(entries,dict):
        entries = entries.get('packages')
    if not isinstance(entries,list) or len(entries)>128:
        return None
    if yaml:
        block = re.search(r'^packages:[ \t]*\n((?:[ \t]+-[^\n]*\n?)+)',yaml,re.M)
        if not block:
            return None
        entries = entries+[s.strip()[1:].strip().strip("'\"") for s in block[1].splitlines()]
    if len(entries)>128:
        return None
    patterns = []
    for entry in entries:
        if not isinstance(entry,str) or len(entry)>256 or not re.fullmatch(r'[\w./*-]+',entry):
            return None
        parts = Path(entry).parts
        if not parts or '..' in parts or '**' in parts or entry.startswith('/'):
            return None
        patterns.append(parts)
    return patterns


def workspace_manager(folder, rules):
    for root,patterns,manager in reversed(rules):
        if root not in folder.parents:
            continue
        if patterns is None:
            return False
        parts = folder.relative_to(root).parts
        if any(len(pattern)==len(parts) and all(fnmatchcase(s,p) for s,p in zip(parts,pattern)) for pattern in patterns):
            return manager
    return None
