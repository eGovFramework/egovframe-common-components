"""Per-launch Claude Code observations. Never return a hook decision or read transcripts."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import stat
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
DELEGATES = ('Agent','Task')
DEFAULT_TITLE = '프로젝트 작업'


def _identity(project):
    info = project.stat()
    return f'{info.st_dev}:{info.st_ino}'


def _status_available(project):
    """Never replace an existing status line or evaluate commands from settings."""
    config = Path(os.environ.get('CLAUDE_CONFIG_DIR') or Path.home()/'.claude')
    files = [config/'settings.json',config/'settings.local.json']
    for folder in (project,*project.parents):
        files.extend((folder/'.claude/settings.json',folder/'.claude/settings.local.json'))
        if (folder/'.git').exists():
            break
    for path in files:
        try:
            if not path.is_absolute() or path.resolve()!=path:
                return False
            fd = os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
            with os.fdopen(fd,'rb') as stream:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_size>262144:
                    return False
                data = json.loads(stream.read(262145))
                if not isinstance(data,dict) or 'statusLine' in data:
                    return False
        except FileNotFoundError:
            continue
        except (OSError,ValueError,RecursionError,RuntimeError):
            return False
    return True


def settings(project):
    """Launch-only hooks and, where unused, the interactive usage callback."""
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
    result = dict(hooks=hooks)
    if _status_available(Path(project)):
        result['statusLine'] = dict(type='command',command=command+' status')
    return json.dumps(result, separators=(',', ':'))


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
    except (ImportError, OSError, ValueError, sqlite3.Error, subprocess.SubprocessError):
        return ''


def _is_claude(model):
    from relay_usage import provider_id
    return provider_id('anthropic/' + model) == 'claude'


def _model(value):
    if isinstance(value,str) and len(value)<=64:
        model=value.removesuffix('[1m]')
        if _optional(_is_claude,model):
            return model
    return ''


def _category(prompt):
    text = prompt[:4000] if isinstance(prompt, str) else ''
    for label,pattern in json.loads(Path(__file__).with_name('agent_titles.json').read_text()):
        if not label:
            text = re.sub(pattern,' ',text,flags=re.I)
        elif re.search(pattern,text,re.I):
            return label
    return DEFAULT_TITLE


def _refused(text):
    if not isinstance(text,str):
        return False
    return bool(re.search(
        r"^(?:(?:sorry[, ]+)?i (?:can't|cannot|won't|am unable to) (?:delegate|spawn (?:a |the )?(?:sub)?agents?)\b"
        r"|(?:상위 지침|지침상|정책상|요청하신 방식으로는|(?:하위 )?에이전트).{0,100}(?:위임|진행|실행|생성)할 수 없|위임할 수 없)",
        text[:256].strip(),re.I))


def _child_usage(project,pid,run,response):
    # PostToolUse(Agent) follows SubagentStop. Only the final API request
    # is reported, and an asynchronous launch has no usage at all.
    child = response.get('agentId')
    usage = response.get('usage')
    if not (isinstance(child,str) and re.fullmatch(r'[A-Za-z0-9_-]{1,128}',child) and isinstance(usage,dict)):
        return
    counts = [usage.get('input_tokens'),usage.get('cache_creation_input_tokens',0),usage.get('cache_read_input_tokens',0)]
    total = sum(counts) if all(type(n) is int and 0<=n<10**12 for n in counts) else None
    import agent_activity
    agent_activity.claude_usage(project,pid,run,_id(run,child),total,usage.get('output_tokens'))


def status(data,identity,launch):
    if not isinstance(data,dict):
        return
    workspace,context,cost = (data.get(k,{}) for k in ('workspace','context_window','cost'))
    if not all(isinstance(v,dict) for v in (workspace,context,cost)):
        return
    root = workspace.get('project_dir')
    session = data.get('session_id')
    if not (isinstance(root,str) and os.path.isabs(root) and _identity(Path(root))==identity
            and isinstance(session,str) and re.fullmatch(r'[A-Za-z0-9_-]{1,128}',session)):
        return
    run = _id(launch,session)
    import agent_activity
    model = data.get('model')
    agent_activity.claude_usage(Path(root),os.getppid(),run,run,context.get('total_input_tokens'),
                                context.get('total_output_tokens'),cost.get('total_cost_usd'),
                                model=_model(model.get('id')) if isinstance(model,dict) else '')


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
    child_usage = None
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
    elif name in ('PostToolUseFailure','PermissionDenied') and data.get('tool_name') in DELEGATES:
        stage = 'denied' if name=='PermissionDenied' else 'delegation_error'
    elif name=='PostToolUse' and data.get('tool_name') in DELEGATES:
        response = data.get('tool_response')
        if isinstance(response,dict) and response.get('status') in ('completed','async_launched'):
            event['delegated'] = True
            if response['status']=='completed':
                child_usage = response
    elif name in ('Stop','SubagentStop') and _refused(data.get('last_assistant_message')):
        state,stage = ('failed' if child else 'waiting'),'refused'
    elif name == 'SessionStart' and data.get('source') == 'compact':
        state = 'running'
    elif name == 'UserPromptSubmit' and not child:
        prompt = data.get('prompt')
        if not (isinstance(prompt,str) and prompt.lstrip().startswith('<task-notification>')):
            event['title'] = _optional(_category,prompt) or DEFAULT_TITLE
            event['newTurn'] = True
    model = _model(data.get('model'))
    if model:
        event['model'] = model
    event.update(state=state, stage=stage)
    import agent_board
    agent_board.record(str(project), pid, event)
    # The hook has a short deadline. Publish the state before the optional
    # post-stop usage lookup, which may race a sibling or a history clear.
    if child_usage is not None:
        _optional(_child_usage,project,pid,run,child_usage)


if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        payload = sys.stdin.buffer.read(MAX_INPUT + 1)
        if len(payload)<=MAX_INPUT:
            if len(sys.argv)==3:
                hook(json.loads(payload),sys.argv[1],sys.argv[2])
            elif sys.argv[3:]==['status']:
                status(json.loads(payload),sys.argv[1],sys.argv[2])
    except (OSError, ImportError, ValueError, RecursionError, sqlite3.Error, subprocess.SubprocessError):
        # Bad input or an unavailable board must not affect permissions or the turn.
        # Stay silent: a traceback could echo paths or hook input into Claude's UI.
        pass
