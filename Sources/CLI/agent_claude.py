"""Per-launch Claude Code observations. Never return a hook decision or read transcripts."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import sqlite3
import subprocess
import sys


EVENTS = {
    'SessionStart': ('waiting', 'start'),
    'UserPromptSubmit': ('running', 'work'),
    'SubagentStart': ('running', 'start'),
    'SubagentStop': ('done', 'finish'),
    'PreToolUse': ('running', 'work'),
    'PostToolUse': ('running', 'work'),
    'PostToolUseFailure': ('running', 'error'),  # Claude can recover and keep working.
    'PermissionRequest': ('blocked', 'ask'),
    'PermissionDenied': ('running', 'error'),  # Nobody is waiting; Claude continues.
    'Notification': ('blocked', 'ask'),
    'Stop': ('waiting', 'finish'),  # End of a turn, not the end of the session.
    'StopFailure': ('failed', 'error'),
    'Interrupt': ('interrupted', 'stop'),
    'SessionEnd': ('done', 'stop'),
}
TOOLS = {
    'Read': 'read', 'Edit': 'edit', 'MultiEdit': 'edit', 'NotebookEdit': 'edit', 'Write': 'write',
    'Grep': 'search', 'Glob': 'search', 'WebSearch': 'search', 'WebFetch': 'read',
    'Bash': 'command', 'PowerShell': 'command', 'Monitor': 'command',
    'Agent': 'delegate', 'Task': 'delegate', 'AskUserQuestion': 'ask', 'ExitPlanMode': 'ask',
}
MAX_INPUT = 4 * 1024 * 1024
# The prompt only selects one of these fixed labels. It is never stored or forwarded.
# First match wins, so the order is the priority.
CATEGORIES = tuple((title, re.compile(pattern, re.I)) for title, pattern in (
    ('오류 수정', r'오류|에러|버그|고쳐|고치|수정|\b(?:fix|bug|error|crash|regression)'),
    ('변경 사항 검토', r'리뷰|검토|변경\s*사항|\b(?:review|diff)'),
    ('동작 검증', r'테스트|검증|확인|\b(?:test|verify|check)'),
    ('자료 조사', r'조사|검색|찾아|알아봐|\b(?:research|search|investigate|find)'),
    ('기능 구현', r'구현|추가|만들|개발|\b(?:implement|add|adds|added|adding|create|build|feature)\b'),
))
DEFAULT_TITLE = '프로젝트 작업'
ROLE_TITLES = {'scout': '자료 조사', 'review': '변경 사항 검토', 'worker': DEFAULT_TITLE}


def _identity(project):
    info = project.stat()
    return f'{info.st_dev}:{info.st_ino}'


def settings(project):
    """One inline --settings argument. Do not read or rewrite any Claude settings file."""
    # Claude runs shell-form hooks via sh -c. Replace that shell so getppid() is
    # Claude, not a short-lived helper. No hook input is interpolated into argv.
    # A missing script during an app update would make Python exit 2, which
    # Claude interprets as a denial even for an observer with onFailure=continue.
    script = shlex.quote(str(Path(__file__).resolve())).replace('${', "$''{")
    command = (f'hook={script}; [ -r "$hook" ] || exit 0; '
               f'exec /usr/bin/python3 -I -B "$hook" {_identity(Path(project))} {secrets.token_hex(16)}')
    handler = dict(type='command', command=command, timeout=1, onFailure='continue')
    # Synchronous hooks preserve pre/post and turn boundaries, including SessionEnd.
    hooks = {name: [dict(hooks=[handler])] for name in EVENTS}
    hooks['Notification'][0]['matcher'] = 'permission_prompt'  # Includes sandbox network prompts.
    return json.dumps(dict(hooks=hooks), separators=(',', ':'))


def _file(project, data, tool):
    from relay_journal import _ref

    fields = data.get('tool_input')
    if not isinstance(fields, dict):
        return ''
    name = fields.get('notebook_path' if tool == 'NotebookEdit' else 'file_path')
    if not isinstance(name, str) or not name or len(name) > 4096 or '\0' in name:
        return ''
    path = Path(name)
    if not path.is_absolute():
        cwd = data.get('cwd')
        if not isinstance(cwd, str) or not os.path.isabs(cwd):
            return ''
        path = Path(cwd) / path
    try:
        # Reject traversal and private refs before resolving anything from the payload.
        if _ref(str(path.relative_to(project))):
            return _ref(str(path.resolve().relative_to(project)))
    except (ValueError, OSError, RuntimeError):
        pass
    return ''


def _role(agent_type):
    name = agent_type.rsplit(':', 1)[-1].lower() if isinstance(agent_type, str) else ''
    if name in ('explore', 'scout'):
        return 'scout'
    if name in ('review', 'reviewer', 'code-reviewer', 'security-reviewer'):
        return 'review'
    return 'worker'


def _optional(func, *args):
    """Optional details must never drop the state event."""
    try:
        return func(*args)
    except (ImportError, OSError, ValueError):
        return ''


def _is_claude(model):
    from relay_usage import provider_id
    return provider_id('anthropic/' + model) == 'claude'


def _category(prompt):
    text = prompt[:4000] if isinstance(prompt, str) else ''
    return next((title for title, pattern in CATEGORIES if pattern.search(text)), DEFAULT_TITLE)


def _id(scope, value):
    return sha256(f'{scope}:{value}'.encode()).hexdigest()[:32]


def hook(data, identity, launch):
    if not isinstance(data, dict):
        return
    name = data.get('hook_event_name')
    if not isinstance(name, str) or name not in EVENTS:
        return
    if name == 'Notification' and data.get('notification_type') != 'permission_prompt':
        return
    session = data.get('session_id')
    child = data.get('agent_id', '')
    if not isinstance(session, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', session):
        return
    if not isinstance(child, str) or not re.fullmatch(r'[A-Za-z0-9_-]{0,128}', child):
        return
    if name in ('SubagentStart', 'SubagentStop') and not child:
        return  # A malformed child event must never end the lead.

    # CLAUDE_PROJECT_DIR is the starting directory, even when a tool changes cwd.
    # Pin it to the launch target, not a path supplied by the event or a replacement checkout.
    project = Path(os.environ.get('CLAUDE_PROJECT_DIR', ''))
    pid = os.getppid()
    if pid <= 1 or not project.is_absolute() or _identity(project) != identity:
        return
    project = project.resolve()
    run = _id(launch, session)
    state, stage = EVENTS[name]
    role = _role(data.get('agent_type')) if child else 'lead'
    event = dict(run=run, id=_id(run, child) if child else run, parent=run if child else '',
                 role=role, kind='claude')
    if name == 'PreToolUse':
        tool = data.get('tool_name')
        if not isinstance(tool, str):
            return
        stage = TOOLS.get(tool, 'work')
        if stage == 'ask':
            state = 'blocked'  # Question or plan approval waits for the user.
        if stage in ('read', 'write', 'edit') and tool != 'WebFetch':
            event['file'] = _optional(_file, project, data, tool)
    elif name == 'PostToolUseFailure' and data.get('is_interrupt') is True:
        state, stage = 'interrupted', 'stop'
    elif name == 'SessionStart' and data.get('source') == 'compact':
        state = 'running'
    elif name == 'UserPromptSubmit' and not child:
        event['title'] = _category(data.get('prompt'))
    elif name == 'SubagentStart':
        event['title'] = ROLE_TITLES[role]
    model = data.get('model')
    if isinstance(model, str) and len(model) <= 64:
        model = model.removesuffix('[1m]')
        if _optional(_is_claude, model):
            event['model'] = model
    event.update(state=state, stage=stage)
    import agent_board
    agent_board.record(str(project), pid, event)


if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        payload = sys.stdin.buffer.read(MAX_INPUT + 1)
        if len(sys.argv) == 3 and len(payload) <= MAX_INPUT:
            hook(json.loads(payload), sys.argv[1], sys.argv[2])
    except (OSError, ImportError, ValueError, RecursionError, sqlite3.Error, subprocess.SubprocessError):
        # Bad input or an unavailable board must not affect permissions or the turn.
        # Stay silent: a traceback could echo paths or hook input into Claude's UI.
        pass
