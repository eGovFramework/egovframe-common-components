"""A dedicated Ghostty -e receipt. Never inspect terminal contents or address a front window."""
import os
import re
import select
import signal
import sqlite3
import subprocess
import termios
import time

import relay
from workbench import require
from workspace_map import digest

MANUAL = '창·표면·입력 또는 자식 작업을 확인할 수 없습니다. 원래 탭에서 수동 정리하세요.'
UNAVAILABLE = (ValueError, OSError, subprocess.SubprocessError, sqlite3.Error, KeyError, TypeError, termios.error)

# Ghostty.sdef gives windows, tabs and terminals stable text IDs. Never use a
# tab index or a title. The only scripting command that changes the UI is focus.
_GHOST = '''on run argv
    set targetTTY to item 1 of argv
    set targetPane to item 2 of argv
    set listing to ""
    if application "Ghostty" is not running then error
    tell application "Ghostty"
        repeat with w in windows
            repeat with t in tabs of w
                repeat with pane in terminals of t
                    set listing to listing & (id of w) & "|" & (id of t) & "|" & (id of pane) & "|" & (tty of pane) & "|" & (pid of pane) & linefeed
                    if targetPane is not "" and (id of pane) is targetPane and (tty of pane) is targetTTY then
                        if (count of terminals of t) is not 1 then error
                        focus pane
                        return "focused"
                    end if
                end repeat
            end repeat
        end repeat
    end tell
    return listing
end run'''


def capture(*args):
    return subprocess.check_output(args, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   timeout=4, text=True, env={'PATH':'/bin:/usr/bin', 'LC_ALL':'C'}).strip()


def birth(pid):
    require(type(pid) is int and pid > 1, MANUAL)
    result = capture('/bin/ps', '-p', str(pid), '-o', 'lstart=')
    require(result, MANUAL)
    return result


def processes():
    # No argv or environment. Keep the full TTY set, including a child that was
    # reparented to launchd after a disconnected leader exited.
    result = {}
    with subprocess.Popen(['/bin/ps', '-axo', 'pid=,ppid=,tty='], stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as ps:
        for line in ps.stdout:
            pid, parent, tty = line.split()
            if int(pid) != ps.pid:
                result[int(pid)] = (int(parent), '/dev/' + tty)
        require(ps.wait() == 0, MANUAL)
    require(os.getpid() in result, MANUAL)
    return result


def occupants(scope, rows):
    tty, pid = scope.get('tty'), scope.get('owner')
    require(isinstance(tty, str) and re.fullmatch('/dev/ttys[0-9]+', tty) and type(pid) is int and pid > 1, MANUAL)
    return {p for p, (parent, device) in rows.items() if device == tty or parent == pid}


def observe(scope, rows, *, idle=False, focus=''):
    members = occupants(scope, rows)
    pid, tty = scope['owner'], scope['tty']
    require(scope['terminal'] == 'ghostty' and pid in members and rows[pid][1] == tty, MANUAL)
    if idle:
        require(members == {pid}, MANUAL)
    app = rows[pid][0]
    require(capture('/bin/ps', '-p', str(app), '-o', 'comm=') == str(relay.TERMINALS['ghostty']), MANUAL)
    started = birth(app)
    instance = digest(app, started, pid, birth(pid), tty, scope['execution'])
    script = ('/usr/bin/osascript', '-e', _GHOST, tty)
    items = [line.split('|') for line in capture(*script, '').splitlines()]
    require(all(len(row) == 5 and all(re.fullmatch('[A-Za-z0-9_:.+-]{1,128}', x) for x in row[:3])
                for row in items), MANUAL)
    matches = [row for row in items if row[3] == tty]
    require(len(matches) == 1, MANUAL)
    window, tab, pane, _, foreground = matches[0]
    require(sum(row[1] == tab or row[2] == pane for row in items) == 1 and
            foreground.isdecimal() and int(foreground) in members, MANUAL)
    identity = digest(instance, window, tab, pane)
    if focus:
        require(identity == focus and capture(*script, pane) == 'focused', MANUAL)
    return dict(identity=identity, tab=digest(tab), app=app, started=started,
                siblings=sorted({digest(row[1]) for row in items if row[1] != tab}))


def tabs(surface):
    # Observe only the same live app instance. A missing instance is not a
    # synthetic empty list and must never cause Ghostty to launch.
    app = surface['app']
    require(birth(app) == surface['started'], MANUAL)
    items = [line.split('|') for line in capture('/usr/bin/osascript', '-e', _GHOST, '', '').splitlines()]
    require(items and all(len(row) == 5 for row in items) and birth(app) == surface['started'], MANUAL)
    result = {digest(row[1]) for row in items}
    require(set(surface['siblings']) <= result and result.intersection([surface['tab'], *surface['siblings']]), MANUAL)
    return sorted(result)


def finish(entry, result):
    request = entry.pop('pending')['id']
    receipt = next(row for row in entry['history'] if row['id'] == request)
    receipt.update(result=result, pending=False)


def empty_input(scope):
    # Called only by the dedicated -e process after OMP has exited. No shell,
    # editor or line discipline can be hiding an unfinished draft. Don't read it.
    return (os.isatty(0) and os.ttyname(0) == scope['tty'] and os.getpid() == scope['owner'] and
            os.tcgetpgrp(0) == os.getpgrp() and not termios.tcgetattr(0)[3] & termios.ICANON and
            not select.select([0], [], [], 0)[0])


def hold(team, scope, watch, check):
    """The app never kills a process. Only the original -e task may return normally."""
    key = scope['execution']
    original = termios.tcgetattr(0)
    mode = termios.tcgetattr(0)
    mode[3] = (mode[3] & ~(termios.ICANON | termios.ECHO)) | termios.ISIG
    mode[6][termios.VMIN] = 1
    mode[6][termios.VTIME] = 0
    terminal = team.ROOT/'team.sqlite'
    armed = interrupted = False
    try:
        termios.tcsetattr(0, termios.TCSANOW, mode)
        deadline = time.monotonic() + 600
        stamp = None
        while time.monotonic() < deadline and empty_input(scope):
            current = terminal.stat().st_mtime_ns
            if current != stamp:
                with team.transaction() as state:
                    entry = state.get('handoffs', {}).get(key, {})
                    if entry.get('watch') != watch or state['stopped']:
                        break
                    if not armed:
                        check(state, entry, False)
                        entry.update(holding=True, until=team.now()+600)
                        armed = True
                        print('작업 종료 · 이 전용 탭은 입력을 받지 않습니다. 10분 내 작업 공간에서 검토 후 정리하거나 여기서 Control-C로 직접 종료하세요.', flush=True)
                    if entry.get('pending'):
                        check(state, entry, True)
                        require(empty_input(scope) and time.monotonic() < deadline, MANUAL)
                        entry.update(holding=False, released=True)
                        finish(entry, '전용 실행 종료 승인 · 탭이 남으면 수동 정리')
                        return
                stamp = current
            select.select([0], [], [], 0.35)
    except UNAVAILABLE:
        pass  # An opted-in receipt whose observation failed is manual-only.
    except KeyboardInterrupt:
        interrupted = True
    finally:
        termios.tcsetattr(0, termios.TCSANOW, original)
    # Expiry, revocation, input or a lost observation must not become a close.
    try:
        with team.transaction() as state:
            entry = state.get('handoffs', {}).get(key, {})
            if entry.get('watch') == watch:
                entry.update(holding=False, manual=True)
                if entry.get('pending'):
                    finish(entry, MANUAL)
    except UNAVAILABLE:
        pass
    if interrupted:
        return
    print('자동 정리 중단 · 입력과 결과를 확인한 후 Control-C로 직접 종료하세요.', flush=True)
    try:
        signal.pause()
    except KeyboardInterrupt:
        return
