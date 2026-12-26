"""Review one existing MARU registration. Never run a client or server to edit settings."""
import os
from pathlib import Path

from capabilities_mcp import revision
import token_agents as owner
import token_runtime
import workbench as w


class ChangeError(ValueError):
    """Fixed messages only; configuration and backup contents stay on this Mac."""


def _spec(agent, tool, folder):
    binary = token_runtime.executable(tool)
    if not binary:
        return None, None
    identity = token_runtime._identity(binary)
    if tool == 'context-mode':
        host = 'claude-code' if agent == 'claude' else agent
        return dict(command=str(binary), args=['server', '--agent', host], type='stdio'), identity
    index = owner.token_docs.mcp_config(folder) if folder else None
    if not index:
        return None, None
    args, env = index
    return dict(command=str(binary), args=args, env=env, type='stdio'), [identity, w.fingerprint(Path(env['INDEX_PATH']))]


def _without(text, tool):
    data = owner._object(text) if text is not None else {}
    servers = data.pop('mcpServers', {})
    selected = servers.pop(tool, None)
    return selected, revision([data, servers])


def _options(agent, folder):
    scope, instructions, settings, hooks = owner.CLIENTS[agent]
    config = owner._File(agent, w.HOME / settings)
    if not config.state:
        return
    directory = (w.HOME / instructions).parent
    extras = {key: owner._read(Path(os.path.normpath(directory / key))) or '' for key in hooks}
    for tool in ('context-mode', 'qmd'):
        active = config.active(tool)
        if not active and (tool in config.owned or config.state['tool'] != tool or
                           config.state['after'] != config.token[0] or config.conflict(tool, extras)):
            continue
        spec, binary = _spec(agent, tool, folder)
        if spec is None:
            continue
        saved = dict(spec=spec, fragment='')
        owned = config.owned.copy()
        if active:
            if owned.pop(tool) != saved:
                continue
        else:
            owned[tool] = saved
        undo = config.state['after'] == config.token[0] and owned == config.state['previous']
        # The owner can restore exact bytes (including a previously absent file).
        # Even a private backup must not reintroduce another author's settings.
        if undo:
            before, others = _without(config.state['before'], tool)
            if before != (None if active else spec) or others != _without(config.text, tool)[1]:
                continue
        elif not active:
            continue
        project = w.fingerprint(folder)[:2] if folder else None
        source = w.fingerprint(config.path) if config.text is not None else None
        token = revision([agent, tool, active, config.token, source, w.fingerprint(config.record), project, binary, extras])
        yield dict(scope=scope, name=tool, restore=not active, token=token), config, spec, owned


def _plans(folder, clients, issues):
    for agent in ('omp', 'claude'):
        scope, _, path, _ = owner.CLIENTS[agent]
        if (scope, w.HOME / path) not in clients:
            continue
        try:
            yield from _options(agent, folder)
        except (OSError, ValueError, RuntimeError, KeyError, AttributeError, TypeError):
            issues.append(scope + ' · 사용자 설정·백업·도구 판본 확인 필요')


def _verified(current, original, tool, expected, owned):
    selected, others = _without(current.text, tool)
    return (selected == expected and others == _without(original.text, tool)[1] and
            current.owned == owned and current.state['before'] == original.text and
            current.state['after'] == current.token[0])


def _apply(plan, config, spec, owned):
    tool = plan['name']
    if plan['restore']:
        config.save(config.state['before'], owned, tool)
    else:
        config.change(tool, spec)
    try:
        current = owner._File(config.agent, config.path)
        if _verified(current, config, tool, spec if plan['restore'] else None, owned):
            return dict(message='선택한 연결을 복원했습니다.' if plan['restore'] else '선택한 연결을 해제했습니다.')
        # Never replace a later edit, even if it happened immediately after our write.
        if (current.state['before'] == config.text and current.state['previous'] == config.owned and
                current.state['tool'] == tool and current.owned == owned and current.state['after'] == current.token[0]):
            current.save(config.text, config.owned, tool)
            raise ChangeError('변경 확인에 실패해 직전 설정으로 복원했습니다.')
    except ChangeError:
        raise
    except (OSError, ValueError, RuntimeError, KeyError, AttributeError, TypeError):
        pass
    raise ChangeError('재조회 실패 또는 다른 변경 감지 · 추가 쓰기를 중단했습니다. 설정과 백업을 확인하세요.')


def manage(folder, clients, token):
    issues = []
    if token is None:
        return dict(changes=[plan for plan, *_ in _plans(folder, clients, issues)], issues=issues)
    with w.package_change():
        for plan, config, spec, owned in _plans(folder, clients, issues):
            if token == plan['token']:
                return _apply(plan, config, spec, owned)
    raise ChangeError('설정·도구·프로젝트 또는 백업이 변경되었습니다. 연결 변경 목록에서 다시 검토하세요.')
