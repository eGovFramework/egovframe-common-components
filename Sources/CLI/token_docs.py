"""Opt-in, project-specific QMD keyword search. Never run QMD in a checkout."""
from contextlib import closing
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import sqlite3
import stat
import subprocess
from tempfile import TemporaryDirectory

import ops
from workbench import require

ROOT = ops.ROOT / 'qmd'
INDEX = 'maru-docs'
DB = INDEX + '.sqlite'
CONFIG = INDEX + '.yml'
ARGS = ['--index', INDEX]
INDEX_FILES = {CONFIG} | {base + suffix for base in (DB, CONFIG + '.lock.sqlite')
                          for suffix in ('', '-wal', '-shm', '-journal')}
SKIP = {'node_modules', 'dist', 'build', 'vendor', 'coverage', 'inbox', 'backups', 'backup'}
PRIVATE = re.compile(r'(?i)secret|credential|private|password|passwd|api[._ -]?key|token|비밀|개인정보|인증정보|(?:^|[._ -])(?:env|keys?|pem|p12|ssh|id_rsa)(?:$|[._ -])')
SECRET = re.compile(r'(?i)-----BEGIN [\w ]*PRIVATE KEY-----|(?:password|passwd|secret|api[ _-]?key|access[ _-]?token|authorization|비밀번호|비밀키)["\']?\s*[:=]\s*\S|\bbearer\s+\S+|\b(?:gh[pousr]_|github_pat_|sk-|AKIA)[\w-]{12,}')
CHANGED = '문서 또는 인덱스 변경 감지 · 다시 확인하세요.'
UNSAFE = '전용 인덱스 경로 또는 설정이 변경되어 차단했습니다.'


def _location(folder):
    require(folder and folder.is_absolute() and folder.resolve() == folder and folder != Path.home()
            and folder.parent != folder and not any(p.startswith('.') for p in folder.parts),
            '프로젝트 선택에서 Git 최상위 폴더를 선택하세요.')
    require(not any(p.casefold() in {'secrets', 'private', 'credentials', 'inbox', 'keychains'}
                    for p in folder.parts[2:]), '민감한 경로는 문서 색인에 사용할 수 없습니다.')
    git = folder / '.git'
    require(not git.is_symlink() and (git.is_dir() or git.is_file()), 'Git 저장소 또는 워크트리만 사용할 수 있습니다.')
    require(ROOT.resolve() == ROOT and ROOT not in folder.parents and folder != ROOT, UNSAFE)
    return ROOT / ops.digest(str(folder))


def _environment(root):
    # QMD 2.9 resolves absolute model files locally or fails, never falling back to HF.
    return dict(QMD_CONFIG_DIR=str(root), INDEX_PATH=str(root / DB), XDG_CACHE_HOME=str(ROOT),
                QMD_EMBED_MODEL='/dev/null/disabled.gguf', QMD_GENERATE_MODEL='/dev/null/disabled.gguf',
                QMD_RERANK_MODEL='/dev/null/disabled.gguf')


def _config(root):
    # JSON is valid YAML. Only a transient, filtered snapshot is visible to `update`.
    # Pin model paths in both places so QMD does not rewrite the config on first use.
    return json.dumps({'collections': {'docs': {'path': str(root.with_suffix('.approved')), 'pattern': '**/*.md'}},
                       'models': {key: '/dev/null/disabled.gguf' for key in ('embed', 'generate', 'rerank')}})


def _state(root, directory=None):
    directory = directory or root
    require(not directory.is_symlink(), UNSAFE)
    if not directory.exists():
        return None
    require(directory.is_dir() and not directory.stat().st_mode & 0o077, UNSAFE)
    for file in directory.iterdir():
        require(file.name in INDEX_FILES and not file.is_symlink() and file.is_file()
                and file.stat().st_nlink == 1, UNSAFE)
    config, db = directory / CONFIG, directory / DB
    require(config.is_file() and config.stat().st_size < 8192 and config.read_text() == _config(root)
            and db.is_file(), UNSAFE)
    try:
        with closing(sqlite3.connect(db.as_uri() + '?mode=ro&immutable=1', uri=True)) as conn:
            require(conn.execute('SELECT name FROM store_collections').fetchall() == [('docs',)], UNSAFE)
            count, other = conn.execute("SELECT count(*), count(*) FILTER (WHERE collection != 'docs') FROM documents WHERE active = 1").fetchone()
            require(not other, UNSAFE)
    except sqlite3.Error:
        raise ValueError(UNSAFE) from None
    info = db.stat()
    return count, info.st_ino, info.st_mtime_ns


def mcp_config(folder):
    try:
        root = _location(folder)
        state = _state(root)
    except (ValueError, OSError, RuntimeError):
        return None
    if state and state[0]:
        return ARGS + ['mcp'], _environment(root)
    return None


def _allowed(name):
    return (not name.startswith('.') and name.casefold() not in SKIP and not PRIVATE.search(name)
            and name.isprintable() and not any(c in name for c in '\\?#'))


def _scan(folder, destination=None):
    docs = folder / 'docs'
    require(not docs.is_symlink() and docs.is_dir(), '프로젝트에 링크가 아닌 docs/ 폴더가 필요합니다.')
    files = []
    total = copied = 0

    def failed(error):
        raise ValueError('문서 접근 권한을 확인하세요.') from error

    # fwalk pins each directory; the leaf open cannot follow a swapped symlink either.
    for base, dirs, names, fd in os.fwalk(docs, onerror=failed, follow_symlinks=False):
        dirs[:] = sorted(d for d in dirs if _allowed(d))
        for name in sorted(names):
            if not name.endswith('.md') or not _allowed(name):
                continue
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= 2*1024*1024:
                continue
            relative = Path(base).relative_to(docs) / name
            total += info.st_size
            require(len(files) < 5000 and total <= 100*1024*1024, '문서 범위 초과 · 최대 5,000개, 합계 100MB')
            files.append((str(relative), info.st_ino, info.st_ctime_ns, info.st_size))
            if destination is None:
                continue
            with os.fdopen(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd), 'rb') as stream:
                require(os.path.samestat(info, os.fstat(stream.fileno())), CHANGED)
                data = stream.read(info.st_size + 1)
                require(len(data) == info.st_size and os.fstat(stream.fileno()).st_ctime_ns == info.st_ctime_ns, CHANGED)
            try:
                text = data.decode('utf-8')
            except UnicodeDecodeError:
                continue
            if not text.strip() or '\0' in text or SECRET.search(text):
                continue
            target = destination / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            copied += 1
    return len(files), ops.digest(files), copied


def _run(cli, root, *args):
    env = dict(PATH=os.environ.get('PATH', os.defpath), HOME=str(Path.home()), **_environment(root))
    try:
        result = subprocess.run([cli, *ARGS, *args], cwd=root, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        raise ValueError('QMD 실행 경로 및 실행 시간을 확인하세요.') from None
    require(result.returncode == 0, 'QMD 실행 실패 · 설치 상태와 디스크 공간을 확인하세요.')
    return result.stdout


def _change(folder, root, state, cli=None, scan=None):
    require(_location(folder) == root and _state(root) == state, CHANGED)
    if scan is None:
        require(state, CHANGED)
        shutil.rmtree(root)
        return '이 프로젝트의 MARU 인덱스를 제거했습니다. 연결한 에이전트를 다시 시작하세요.'
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with TemporaryDirectory(dir=ROOT) as tmp:
        new, old = Path(tmp) / 'new', Path(tmp) / 'old'
        new.mkdir(mode=0o700)
        source = root.with_suffix('.approved')
        require(not source.is_symlink() and not source.exists(), UNSAFE)
        source.mkdir(mode=0o700)
        try:
            count, digest, copied = _scan(folder, source)
            require((count, digest) == scan[:2], CHANGED)
            require(copied, '안전한 UTF-8 문서가 없습니다. 이전 인덱스는 필요한 경우 제거하세요.')
            (new / CONFIG).write_text(_config(root))
            _run(cli, new, 'update')
            require(_state(root, new)[0] == copied, '일부 문서 색인 실패 · 이전 상태를 유지합니다.')
        finally:
            shutil.rmtree(source)
        require(_state(root) == state, CHANGED)
        if state:
            root.rename(old)
        try:
            new.rename(root)
        except OSError:
            if state:
                old.rename(root)
            raise
    return f'문서 {copied}개 색인 완료 · 후보 중 {count-copied}개 제외. 연결한 에이전트를 다시 시작하세요.'


def _search(cli, folder, root, state, query):
    require(_location(folder) == root and _state(root) == state, CHANGED)
    require(query and len(query) <= 160 and query.isprintable() and not query.startswith('-') and not SECRET.search(query),
            '민감정보가 없는 검색어를 160자 이내로 입력하세요.')
    rows = json.loads(_run(cli, root, 'search', query, '-c', 'docs', '-n', '5', '--json'))
    lines = []
    for row in rows[:5]:
        path = row['file'].split('?', 1)[0]
        require(path.startswith('qmd://docs/'), UNSAFE)
        snippet = ' '.join(row.get('snippet', '').split())[:300]
        lines.append(f"{path[6:]} · {row.get('line', 1)}행\n{snippet}")
    return '\n\n'.join(lines) or '검색 결과가 없습니다.'


def panel(page, bins):
    folder, cli = page.folder, bins.get('qmd')
    title = 'QMD · 로컬 문서 검색 (BM25)'
    try:
        root = _location(folder)
        state = _state(root)
    except ValueError as error:
        page.row(title, str(error))
        return
    except (OSError, RuntimeError):
        page.row(title, UNSAFE)
        return
    detail = f'색인 {state[0]}개' if state else '인덱스 없음'
    page.row(title, detail + ' · 프로젝트 전용 · 자동 임베딩 및 모델 다운로드 없음')
    identity = [folder.stat().st_ino, state, cli]
    if state:
        page.action('qmd-remove', '인덱스 제거', '선택한 프로젝트의 MARU 문서 인덱스만 삭제합니다. 원문 및 다른 컬렉션은 유지합니다.',
                    lambda: _change(folder, root, state), identity)
    if not cli:
        page.row('QMD 미설치', '설치 후 docs/ 문서를 추가하고 검색할 수 있습니다.')
        return
    try:
        scan = _scan(folder)
        require(scan[0], '추가 가능한 docs/**/*.md 문서가 없습니다.')
    except (ValueError, OSError) as error:
        page.row('색인 대상', str(error) if isinstance(error, ValueError) else '문서 접근 권한을 확인하세요.')
    else:
        label = '색인 갱신' if state else '색인 추가'
        text = (f'선택한 Git 프로젝트 · docs/**/*.md 후보 {scan[0]}개\n'
                '숨김·민감 경로, 링크, 2MB 초과 파일, 비밀키 등 의심 내용은 제외합니다. 탐지는 완전하지 않습니다.\n'
                '원문이 로컬 DB에 저장되므로 공개 가능한 문서만 승인하세요. 갱신 시 이전 색인을 교체합니다.')
        page.row('색인 대상', text)
        page.action('qmd-update' if state else 'qmd-add', label, text,
                    lambda: _change(folder, root, state, cli, scan), identity + [scan])
    if state and state[0]:
        def shell_path(path):
            if Path.home() in path.parents:
                return '"$HOME"/' + shlex.quote(str(path.relative_to(Path.home())))
            return shlex.quote(str(path))

        command = (f'maru={shell_path(root)}; QMD_CONFIG_DIR="$maru" INDEX_PATH="$maru/{DB}" '
                   f'{shell_path(Path(cli))} --index {INDEX} search 검색어 -c docs')
        page.row('키워드 검색', '검색어를 입력하세요. 저장된 색인에서 최대 5건을 찾습니다.\nCLI: ' + command)
        query = page.name.strip()
        page.action('qmd-search', '문서 검색', '입력한 검색어로 이 프로젝트의 로컬 색인만 검색합니다.',
                    lambda: _search(cli, folder, root, state, query), identity)
