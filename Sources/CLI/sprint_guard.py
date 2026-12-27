"""Local sprint preview. Relay remains the only issuer and consumer of launch approvals."""
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ops
import portfolio
from relay_journal import _display_text, _number, _redact_notes, _ref
from workbench import require


def _project_path(project):
    root = Path(project)
    require(not re.search(r'[\0\ud800-\udfff]', str(root)), '프로젝트 실제 경로를 확인하세요.')
    return root


def repository(project):
    root = _project_path(project)
    require(root.is_absolute() and root.resolve() == root and root.is_dir() and
            not (root/'.git').is_symlink(), '프로젝트 실제 경로를 확인하세요.')
    top = portfolio.local_git(root, 'rev-parse', '--show-toplevel')
    require(not top.returncode and Path(top.stdout.rstrip('\n')).samefile(root),
            'Git 저장소의 최상위 폴더에서 시작하세요.')
    status = portfolio.local_git(root, 'status', '--porcelain=v2', '-z', '--branch', '--no-ahead-behind',
                                 '--no-renames', '--untracked-files=all', '--ignore-submodules=none')
    require(not status.returncode and '\ufffd' not in status.stdout, 'Git 변경 상태를 확인할 수 없습니다.')
    branch = head = None
    files, changes = [], []
    for row in status.stdout.split('\0'):
        if row.startswith('# branch.head '):
            branch = row[14:]
        elif row.startswith('# branch.oid '):
            head = row[13:]
        elif row and not row.startswith('# '):
            require(row.startswith(('1 ', '? ')), '충돌 또는 하위 저장소 변경을 먼저 확인하세요.')
            fields = row.split(' ', 8 if row[0] == '1' else 1)
            require(row[0] == '?' or fields[2] == 'N...', '하위 저장소 변경을 먼저 확인하세요.')
            # Status alone cannot distinguish two edits to the same dirty file. Bind its
            # identity and change time too, without reading file contents or following links.
            path = root/fields[-1]
            try:
                s = path.lstat()
                stamp = (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)
            except FileNotFoundError:
                stamp = None
            changes.append((row, stamp))
            if len(files) < 24 and _ref(fields[-1]):
                files.append(('?' if row[0] == '?' else fields[1]) + ' ' + fields[-1])
    require(branch and head, '브랜치와 커밋을 확인할 수 없습니다.')
    guard = dict(branch=ops.digest(branch), head=head, changes=ops.digest(changes))
    display = f"브랜치 · {_ref(branch) or '이름 비공개'} · {head[:12]}\n미커밋 변경 · {len(changes)}개"
    if files:
        display += '\n' + '\n'.join(files)
    if len(changes) > len(files):
        display += '\n민감한 경로 또는 24개를 넘는 경로는 생략합니다.'
    return guard, display


def compare(saved, current):
    require(saved, '이 기록에는 저장소 확인 정보가 없습니다. 새 세션으로 시작하세요.')
    for key, name in [('branch', '브랜치'), ('head', '커밋'), ('changes', '미커밋 변경')]:
        require(saved.get(key) == current[key], name + ' 상태가 달라졌습니다. 새 세션으로 시작하세요.')


def _checkpoint(row, project, identity):
    import relay
    sid = row['id']
    if (not isinstance(sid, str) or not re.fullmatch('[a-f0-9]{32}', sid) or
            not _number(row['updated']) or not isinstance(row['repo'], str) or
            not all(isinstance(row[key], str) for key in ('model', 'goal', 'summary', 'memoGoal', 'memoSummary'))):
        return None
    folder = relay.ROOT/sid
    try:
        if folder.is_symlink() or folder.resolve() != folder:
            return None
        scope = relay.read(folder/'scope.json')
        if (not isinstance(scope, dict) or scope.get('project') != project or
                scope.get('identity') != identity or not all(type(n) is int for n in scope['identity'])):
            return None
        repo = json.loads(row['repo'])
    except (OSError, ValueError, RecursionError):
        return None
    if not isinstance(repo, dict):
        return None
    # The journal stores {} when Git metadata was unavailable.
    files = repo.get('files') if repo else []
    if (not isinstance(files, list) or len(files) > 24 or
            not all(isinstance(f, str) and _ref(re.sub(r'^(?:\?|[.MADRCUT]{2}) ', '', f)) for f in files)):
        return None
    notes = _redact_notes(row)
    return dict(id=sid, model=row['model'], updated=row['updated'], goal=notes['memoGoal'] or notes['goal'],
                summary=notes['memoSummary'] or notes['summary'], files=files)


def checkpoints(project):
    import relay
    require(relay.ROOT.resolve() == relay.ROOT, '협업 기록 경로를 확인하세요.')
    info = _project_path(project).stat()
    identity = [info.st_dev, info.st_ino]
    db = relay.Journal(relay.ROOT/'sessions.sqlite3')
    with db._db() as conn:
        conn.text_factory = _display_text
        rows = conn.execute('''SELECT id, model, updated, memoGoal, memoSummary, goal, summary, repo FROM sessions
            WHERE checkpoint=1 AND project=? AND state IN ('completed','interrupted')
            ORDER BY updated DESC''', (project,))
        result = []
        for row in rows:
            item = _checkpoint(row, project, identity)
            if item is not None:
                result.append(item)
        return result


def registered_project(project):
    import agent_hub, relay
    root = _project_path(project)
    message = '등록된 개인 프로젝트 경로와 분류를 확인하세요.'
    require(root.is_absolute() and root.resolve() == root and root.is_dir() and
            root not in (relay.w.HOME, Path('/')), message)
    projects = agent_hub.projects()[0]
    if project not in projects:
        key = portfolio.path_key(project)
        project = next((p for p in projects if portfolio.path_key(p) == key and root.samefile(p)), None)
    require(project and portfolio.personal_project(Path(project)), message)
    return project


def main(action, data):
    import relay
    project = registered_project(data['project'])
    if action in ('timeline','focus-run'):
        import relay_timeline
        require(relay.ROOT.resolve() == relay.ROOT, '협업 기록 경로를 확인하세요.')
        db = relay.Journal(relay.ROOT/'sessions.sqlite3')
        if action == 'focus-run':
            return relay_timeline.focus(db,project,data['execution'])
        return relay_timeline.timeline(db,project)
    if action == 'checkpoints':
        return checkpoints(project)
    require(action in ('plan', 'launch', 'resume-plan', 'resume'), '스프린트 실행 요청을 확인하세요.')
    return relay.main(action, dict(data, project=project), sprint_project=project)


if __name__ == '__main__':
    try:
        result = main(sys.argv[1], json.loads(sys.stdin.buffer.read(65536).decode('utf-8')))
        print(json.dumps(result, ensure_ascii=False, allow_nan=False))
    except (OSError, ValueError, KeyError, IndexError, TypeError, RecursionError, sqlite3.Error, subprocess.SubprocessError) as exc:
        sys.exit(str(exc) if type(exc) is ValueError and re.search('[가-힣]', str(exc))
                 else '프로젝트와 협업 기록을 확인하세요.')
