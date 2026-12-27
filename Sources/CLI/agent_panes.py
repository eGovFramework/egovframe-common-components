"""Herdr 기본 agent pane 읽기 전용 관측. 이동(agent.focus)만 관리 실행 영수증 확인 후 수행한다.
프롬프트, 셸 입력, 터미널 읽기, 새 pane 생성은 하지 않는다."""
import hashlib
import os
from pathlib import Path
import re
import time

import herdr_spaces as hs
import portfolio
import workspace_map as mapping
from workbench import require

TOOLS = ('omp', 'claude', 'codex', 'agy', 'copilot', 'gemini', 'opencode', 'amp', 'droid', 'pi')
STATES = dict(working=('running', '작업 중'), idle=('waiting', '입력 대기'),
              blocked=('blocked', '확인 필요'), done=('done', '종료'))
UNKNOWN = ('unknown', '확인 불가')
ERRORS = (OSError, KeyError, TypeError, ValueError)


def _epoch(birth):
    # ps lstart는 지역 시각이다. 해석할 수 없으면 조회 시각 대신 0을 쓴다.
    try:
        return time.mktime(time.strptime(' '.join(birth.split()), '%a %b %d %H:%M:%S %Y'))
    except (OverflowError, ValueError):
        return 0.0


def _live_group(pid):
    # Herdr has already matched the foreground executable. If ps cannot report
    # a start time, verify its group for display only, never for a focus ticket.
    try:
        return os.getpgid(pid) == pid
    except (OSError, OverflowError):
        return False


class _Scan:
    """한 세션의 고정된 스냅샷. 같은 세대에서만 프로세스 정보를 묻는다."""
    def __init__(self, project, managed, snapshot, observation, *, focusing=False):
        self.project, self.managed, self.roots = project, managed, None
        self.focusing = focusing
        self.key = mapping.canonical(project)
        self.stamp, self.snap = observation.stamp, snapshot
        self.obs = observation

    @classmethod
    def inspect(cls, project, path, managed, *, focusing=False):
        stamp, snapshot = mapping.inspect_session(path)
        return cls(project, managed, snapshot, hs._Observation(path, stamp), focusing=focusing)

    def receipt(self, agent):
        """현재 세대의 유효한 maru-spaces 실행 영수증. 하나라도 불확실하면 None."""
        name, snap = agent.get('name'), self.snap
        if not self.managed or not re.fullmatch('maru-[0-9a-f]{24}', name or ''):
            return None
        if (sum(a.get('name') == name for a in snap['agents']) != 1
                or sum(a['terminal_id'] == agent['terminal_id'] for a in snap['agents']) != 1
                or sum(p.get('pane_id') == agent.get('pane_id') for p in snap['panes']) != 1):
            return None
        try:
            if self.roots is None:
                # A view refresh must not launch Git discovery for every repository.
                # Before moving, resolve the complete inventory and reject ambiguous workspaces.
                if self.focusing:
                    self.roots = hs._projects()[1]
                else:
                    uid = hashlib.sha256(os.fsencode(self.key)).hexdigest()
                    self.roots = {self.key: dict(id=uid, path=self.project,
                                  personalAllowed=portfolio.personal_project(Path(self.project)))}
            row = self.roots.get(portfolio.path_key(self.project))
            if row and mapping.automatic(snap, self.roots).get(row['id']) == agent['workspace_id']:
                return self.obs.receipt(agent, row)
        except ERRORS:
            pass
        return None

    def row(self, agent, kind):
        record = self.receipt(agent)
        try:
            pid = record['pid'] if record else self.obs.foreground(agent, kind)
        except ERRORS:
            pid = 0
        birth = record['birth'] if record else hs._birth(pid) if pid else ''
        status = agent.get('agent_status')
        state, stage = STATES.get(status, UNKNOWN)
        # 전경 프로세스가 살아 있어도 작업 중인지 입력 대기인지는 추정하지 않는다.
        active = status in ('working', 'blocked') or (
            status in ('idle', 'unknown') and bool(pid and (birth or _live_group(pid))))
        if status == 'unknown' and active:
            stage = '전경 프로세스 확인'
        # 서버 세대, 창, 실행 pid/생성시간 중 하나라도 바뀌면 id도 바뀐다.
        uid = mapping.digest('agent-pane', self.stamp, agent.get('workspace_id'), agent.get('pane_id'),
                             agent['terminal_id'], kind, pid, birth)
        return dict(id=uid, parent='', run=uid, role='lead', kind=kind, model=(record or {}).get('model') or '',
                    state=state, stage=stage, title='', file='', started=_epoch(birth), updated=0.0,
                    active=active, steps=[], focusable=bool(record), pid=pid if birth else 0,
                    terminal=str(agent['terminal_id']) if record else None)

    def rows(self):
        """(행, 원본 agent) 목록. terminal 중복은 제거하고 프로젝트 경로가 정확히 같은 것만 남긴다."""
        seen, found = set(), []
        for agent in self.snap['agents']:
            terminal, kind = agent['terminal_id'], hs._kind(agent)
            if not agent.get('agent') or terminal in seen:
                continue
            seen.add(terminal)
            if (kind in TOOLS and mapping.canonical(agent.get('foreground_cwd') or agent.get('cwd')) == self.key
                    and not self.obs.returned_to_shell(agent)):
                found.append((self.row(agent, kind), agent))
        return found


def inventory_rows(project, managed, snapshot, observation):
    return [row for row, _ in _Scan(project, managed, snapshot, observation).rows()]


def report(rows, failed):
    rows.sort(key=lambda r: (-r['started'], r['id']))
    return rows, [f'Herdr 세션 {failed}개를 확인하지 못했습니다.'] if failed else []


def observe(project):
    """모든 실행 중 Herdr 세션의 프로젝트 에이전트 행과 issues. project는 정규화된 절대 경로."""
    if not mapping.canonical(project):
        return [], ['프로젝트 경로를 확인하세요.']
    try:
        sessions = hs._sessions()
    except ERRORS:
        return [], [hs.CHECK]
    rows, failed = [], 0
    for name, path in sessions.items():
        try:
            rows += [row for row, _ in _Scan.inspect(project, path, name == hs.SESSION).rows()]
        except ERRORS:
            failed += 1
    return report(rows, failed)


def focus(project, id):
    """현재 세대를 다시 확인한 관리 에이전트만 agent.focus. 실패 시 ValueError(안전한 한국어)."""
    require(isinstance(id, str) and re.fullmatch('[0-9a-f]{64}', id) and mapping.canonical(project),
            mapping.CHANGED)
    try:
        with hs._lock():
            path = hs._sessions().get(hs.SESSION)
            require(path, hs.OFFLINE)
            scan = _Scan.inspect(project, path, True, focusing=True)
            found = [agent for row, agent in scan.rows() if row['id'] == id and row['focusable']]
            require(len(found) == 1, mapping.CHANGED)
            mapping.rpc(path, scan.stamp, 'agent.focus', dict(target=found[0]['name']))
    except (OSError, KeyError, TypeError):
        raise ValueError(hs.CHECK) from None
    return dict(ok=True)
