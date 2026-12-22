"""Summarize only the selected inventory entry, without executing its tools or contacting GitHub."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import portfolio
import project_check
import project_tasks
import workbench as w


def selected(path):
    folder = Path(path)
    w.require(folder.is_absolute() and folder.resolve() == folder and folder.is_dir()
              and portfolio.project_group(folder) in portfolio.GROUPS
              and not folder.name.startswith('.') and not (folder/'.git').is_symlink(),
              '프로젝트 위치가 바뀌었습니다. 목록을 새로고침하세요.')
    return folder


def linked(folder):
    try:
        return w.repo('agents-workbench').resolve() == folder
    except (ValueError, OSError):
        return False


def summary(folder):
    result = dict(warnings=[])
    try:
        tasks = project_tasks.local_tasks(folder)
        pending = []
        task_count = todo_count = 0
        for item in tasks['rows']:
            if item['closed']:
                continue
            if item['kind'] == '작업':
                task_count += 1
            else:
                todo_count += 1
            if len(pending) < 4:
                pending.append(item['title'][:120])
        result.update(tasks=task_count, todos=todo_count, pending=pending)
        result['warnings'].extend(tasks['notes'])
    except (ValueError, OSError):
        result['warnings'].append('작업 목록을 읽지 못했습니다.')
    try:
        checks = project_check.inspect(folder)
        result.update(ready=checks['ready'], required=checks['required'],
                      commands=sum(item['available'] for item in checks['commands']))
    except (ValueError, OSError):
        result['warnings'].append('환경을 확인할 수 없습니다.')
    return result


if __name__ == '__main__':
    try:
        w.require(len(sys.argv) == 3 and sys.argv[1] in ('summary', 'linked'), '프로젝트와 조회 항목을 확인하세요.')
        target = selected(sys.argv[2])
        print(json.dumps(linked(target) if sys.argv[1] == 'linked' else summary(target), ensure_ascii=False))
    except (OSError, RuntimeError, ValueError) as exc:
        sys.exit(str(exc))
