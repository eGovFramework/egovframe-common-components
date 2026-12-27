"""maru agents watch: 병렬 에이전트 curses 대시보드 (읽기 전용, 포커스만 예외).

넓은 화면은 표 + 하단 상세, 좁거나(폭 62칸 이하) 낮은 화면은 한 줄 요약 + 공간만큼의 상세를 쓴다.
"""
import curses
import locale
import sys
import threading
import time
import unicodedata

ROLE = {"lead": "리드", "worker": "작업", "scout": "탐색", "review": "검토"}
STATE = {"running": "실행", "waiting": "대기", "blocked": "막힘", "done": "완료",
         "failed": "실패", "interrupted": "중단", "unknown": "미상"}
# 넓은 화면(폭 63칸 이상) 표 구성. 첫 번째로 "작업" 열이 10칸 이상 남는 구성을 쓴다. 폭 0은 남는 공간.
TIERS = [
    [("역할", 14), ("상태", 6), ("단계", 10), ("모델", 16), ("작업", 0), ("경과", 6), ("최근", 6), ("토큰", 7), ("비용", 7)],
    [("역할", 14), ("상태", 6), ("단계", 10), ("작업", 0), ("최근", 6)],
]
NARROW = 62  # 이 폭(표시 가능 칸) 이하이면 좁은 패널용 요약 줄을 쓴다
HELPS = ["↑↓/jk 이동  PgUp/PgDn  g/G 처음/끝  Enter 포커스  h 이력  r 새로고침  q 종료",
         "↑↓ 이동  Enter 포커스  h 이력  q 종료",
         "↑↓ Enter  h 이력  q 종료",
         "h 이력  q 종료"]
# snapshot/focus 호출에서 예상되는 실패만 잡는다(그 외 예외는 숨기지 않는다).
EXPECTED = (OSError, RuntimeError, ValueError, LookupError, TypeError, AttributeError)


def cw(c):
    if unicodedata.combining(c):
        return 0
    return 2 if unicodedata.east_asian_width(c) in "WF" else 1


def width(s):
    return sum(map(cw, s))


def clean(s):
    return "".join(" " if unicodedata.category(c).startswith("C") else c for c in str(s))


def fit(s, w):
    """표시 셀 폭 w에 맞춰 자르고(…) 공백으로 채운다."""
    if w <= 0:
        return ""
    s = clean(s)
    lim = w if width(s) <= w else w - 1
    out, n = "", 0
    for c in s:
        if n + cw(c) > lim:
            break
        out, n = out + c, n + cw(c)
    if lim < w:
        out, n = out + "…", n + 1
    return out + " " * (w - n)


def pick(w, *opts):
    """w칸에 들어가는 첫 후보(없으면 마지막 후보)."""
    return next((o for o in opts if width(o) <= w), opts[-1])


def dur(sec):
    sec = max(0, int(sec))
    for unit, name in ((86400, "일"), (3600, "시간"), (60, "분")):
        if sec >= unit:
            return "%d%s" % (sec // unit, name)
    return "%d초" % sec


def num(r, key):
    try:
        return float(r.get(key) or 0)
    except (TypeError, ValueError):
        return 0.0


def elapsed(r, now):
    started, end = num(r, "started"), now if r.get("active") else num(r, "updated")
    return dur(end - started) if end and started else "-"


def ago(r, now):
    return dur(now - num(r, "updated")) if num(r, "updated") else "-"


def tok(n):
    n = int(n)
    return "%.1fM" % (n / 1e6) if n >= 1e6 else "%dk" % (n // 1000) if n >= 1000 else str(n)


def text(r, key):
    return clean(r.get(key) or "")


def model(r):
    return "/".join(x for x in (text(r, "kind"), text(r, "model")) if x)


def normalize(data):
    rows = [dict(r, id=str(r["id"])) for r in data.get("rows", []) if isinstance(r, dict) and r.get("id")]
    return rows, [clean(i) for i in data.get("issues", [])]


def depths(rows):
    """id별 중첩 깊이(루트 0). 부모 행이 없거나 순환이어도 멈춘다."""
    parent = {r["id"]: str(r.get("parent") or "") for r in rows}
    out = {}
    for rid in parent:
        d, cur, seen = 0, rid, {rid}
        while parent[cur]:
            d += 1
            cur = parent[cur]
            if cur not in parent or cur in seen:
                break
            seen.add(cur)
        out[rid] = d
    return out


def rolecell(r, d, narrow):
    """깊이 d의 트리 표시 + 역할. 루트는 넓은 화면에서 종류(kind), 좁은 화면에서 역할."""
    if not d:
        return text(r, "kind") or "리드"
    label = ROLE.get(r.get("role"), "위임")
    if narrow:
        return " " * min(d - 1, 3) + "└" + label
    return "  " * min(d - 1, 2) + "└ " + label


def spawn(fn, *args):
    """UI를 막지 않도록 백그라운드에서 실행하고 결과 상자를 돌려준다. 성공이면 "val"이 있다."""
    box = {"done": False}

    def run():
        try:
            box["val"] = fn(*args)
        except EXPECTED as e:  # 실패는 화면에서 구분 표시
            box["err"] = e
        finally:
            box["done"] = True

    threading.Thread(target=run, daemon=True).start()
    return box


class Board:
    def __init__(self, scr, project, snapshot, focus):
        self.scr, self.project, self.snapshot, self.focus = scr, project, snapshot, focus
        self.rows, self.issues, self.depth = [], [], {}
        self.loaded = self.err = self.hist = self.dirty = False
        self.sel, self.idx, self.top, self.area = "", 0, 0, 1
        self.job = self.fjob = None
        self.ok_at = self.last = 0.0
        self.msg, self.msg_until, self.sec = "", 0.0, -1
        self.colors = {}
        try:
            curses.curs_set(0)
            curses.start_color()
            curses.use_default_colors()
            for i, c in enumerate((curses.COLOR_GREEN, curses.COLOR_YELLOW, curses.COLOR_RED), 1):
                curses.init_pair(i, c, -1)
                self.colors[i] = curses.color_pair(i)
        except curses.error:
            pass

    # --- 데이터 ---
    def visible(self):
        return [r for r in self.rows if self.hist or r.get("active")]

    def settle(self):
        """선택 id를 유지하고, 사라졌으면 같은 위치 근처 항목을 고른다."""
        v = self.visible()
        ids = [r["id"] for r in v]
        if self.sel in ids:
            self.idx = ids.index(self.sel)
        else:
            self.idx = min(self.idx, max(0, len(v) - 1))
            self.sel = ids[self.idx] if v else ""
        self.dirty = True

    def say(self, s):
        self.msg, self.msg_until, self.dirty = s, time.monotonic() + 4, True

    def refresh(self, now):
        if not self.job:
            self.job = spawn(lambda: normalize(self.snapshot(self.project)))
            self.last = now

    def poll(self, now):
        if self.job and self.job["done"]:
            j, self.job, self.dirty, self.loaded = self.job, None, True, True
            self.err = "val" not in j
            if not self.err:  # 실패하면 이전 목록 유지
                (self.rows, self.issues), self.ok_at = j["val"], time.time()
                self.depth = depths(self.rows)
                self.settle()
        if self.fjob and self.fjob["done"]:
            f, self.fjob = self.fjob, None
            ok = "val" in f and isinstance(f["val"], dict) and f["val"].get("ok")
            self.say("포커스 이동됨" if ok else "포커스 실패: " + (clean(f.get("err", "")) or "응답 없음")[:60])
        # 활성 에이전트가 있으면 1초, 없으면 3초 간격
        if not self.loaded or now - self.last >= (1 if any(r.get("active") for r in self.rows) else 3):
            self.refresh(now)

    # --- 입력 ---
    def key(self, k):
        v = self.visible()
        n = len(v)
        moves = {curses.KEY_UP: -1, ord("k"): -1, curses.KEY_DOWN: 1, ord("j"): 1,
                 curses.KEY_PPAGE: 1 - self.area, curses.KEY_NPAGE: self.area - 1}
        if k == curses.KEY_RESIZE:
            self.scr.clear()
            self.dirty = True
        elif n and (k in moves or k in (curses.KEY_HOME, ord("g"), curses.KEY_END, ord("G"))):
            i = self.idx + moves[k] if k in moves else 0 if k in (curses.KEY_HOME, ord("g")) else n - 1
            self.idx = max(0, min(n - 1, i))
            self.sel, self.dirty = v[self.idx]["id"], True
        elif k == ord("h"):
            self.hist = not self.hist
            self.settle()
        elif k == ord("r"):
            self.refresh(time.monotonic())
            self.say("새로고침 중…")
        elif k in (10, 13, curses.KEY_ENTER) and n:
            r = v[self.idx]
            if not r.get("focusable"):
                self.say("포커스할 수 없는 항목입니다")
            elif self.fjob:
                self.say("포커스 처리 중입니다")
            else:
                self.fjob = spawn(self.focus, self.project, r["id"])
                self.say("포커스 요청 중…")

    # --- 그리기 ---
    def put(self, y, s, attr=0):
        try:
            self.scr.addstr(y, 0, s, attr)
        except curses.error:
            pass

    def level(self, r):
        return self.depth.get(r["id"], 1 if r.get("parent") else 0)

    def line(self, r, cols, flex, now):
        """넓은 화면의 표 한 줄."""
        cell = {
            "역할": rolecell(r, self.level(r), False),
            "상태": STATE.get(r.get("state"), "미상"),
            "단계": text(r, "stage"),
            "모델": model(r),
            "작업": ("[충돌] " if r.get("conflict") else "") + (" · ".join(x for x in (text(r, "title"), text(r, "file")) if x) or "-"),
            "경과": elapsed(r, now),
            "최근": ago(r, now),
            "토큰": tok(num(r, "input") + num(r, "output")) if r.get("input") is not None or r.get("output") is not None else "-",
            "비용": "$%.2f" % r["cost"] if r.get("cost") is not None else "-",
        }
        return ("!" if r.get("conflict") else " ") + " " + " ".join(fit(cell[n], c or flex) for n, c in cols)

    def compact(self, r, W):
        """좁은 패널의 한 줄: 트리·역할 / 상태 / 단계·작업·파일."""
        work = " · ".join(x for x in (text(r, "stage"), text(r, "title"), text(r, "file")) if x) or "-"
        return ("!" if r.get("conflict") else " ") + fit(rolecell(r, self.level(r), True), 8) + " " + \
            fit(STATE.get(r.get("state"), "미상"), 4) + " " + fit(work, W - 15)

    def attr(self, r):
        c, state = self.colors.get, r.get("state")
        if r.get("conflict") or state in ("failed", "blocked"):
            return c(3, 0) | curses.A_BOLD
        return {"running": c(1, 0), "waiting": c(2, 0)}.get(state, curses.A_DIM)

    def draw(self, now):
        h, w = self.scr.getmaxyx()
        self.scr.erase()
        if h < 5 or w < 30:
            self.put(0, fit("화면이 너무 작습니다 (q 종료)", w - 1))
            return self.scr.noutrefresh()
        W, v, mono = w - 1, self.visible(), time.monotonic()
        narrow = W <= NARROW
        head = 0 if narrow else 1  # 표 머리글은 넓은 화면에만
        body = h - 3 - head  # 제목·상태·도움말 줄 제외
        # 상세: 큰 화면은 구분선+4줄, 작은 화면은 남는 공간의 1/3(최대 4줄)
        k, sep = (4, 1) if not narrow and h >= 18 else (min(4, body // 3), 0)
        self.area = max(1, body - k - sep)
        self.idx = max(0, min(self.idx, len(v) - 1))
        self.top = min(max(self.top, self.idx - self.area + 1), self.idx) if v else 0
        active = sum(1 for r in self.rows if r.get("active"))
        pos = "%d/%d" % (self.idx + 1, len(v)) if v else "0/0"
        hist = "표시" if self.hist else "숨김"
        title = pick(W - len(pos) - 1,
                     "MARU 에이전트  활성 %d · 전체 %d · 이력 %s" % (active, len(self.rows), hist),
                     "활성 %d · 전체 %d · 이력 %s" % (active, len(self.rows), hist),
                     "활성 %d/%d 이력%s" % (active, len(self.rows), "켬" if self.hist else "끔"))
        self.put(0, fit(title, W - len(pos) - 1) + " " + pos, curses.A_BOLD)
        cols = next((t for t in TIERS if W - 2 - sum(c for _, c in t) - len(t) + 1 >= 10), TIERS[-1])
        flex = W - 2 - sum(c for _, c in cols) - len(cols) + 1
        if head:
            self.put(1, fit("  " + " ".join(fit(n, c or flex) for n, c in cols), W), curses.A_DIM)
        if not v:
            empty = "불러오는 중…" if not self.loaded else pick(W, "활성 에이전트가 없습니다 (h: 이력 보기)", "활성 없음 (h 이력)")
            self.put(1 + head, fit(empty, W))
        for y, r in enumerate(v[self.top:self.top + self.area], 1 + head):
            a = self.attr(r) | (curses.A_REVERSE if r["id"] == self.sel else 0)
            self.put(y, fit(self.compact(r, W) if narrow else self.line(r, cols, flex, now), W), a)
        if k and v:
            self.draw_detail(v[self.idx], h - 2 - k - sep, W, now, k, sep, narrow)
        self.put(h - 2, *self.status(now, mono, W))
        self.put(h - 1, fit(pick(W, *HELPS), W), curses.A_DIM)
        self.scr.noutrefresh()

    def detail(self, r, W, now, narrow):
        """선택 행의 상세 줄(중요한 것부터). 공간이 모자라면 앞쪽만 쓴다."""
        i, o = (tok(r[k]) if r.get(k) is not None else "-" for k in ("input", "output"))
        steps = [s for s in r.get("steps") or [] if isinstance(s, dict)][:3]
        recent = " · ".join("%s(%s 전)" % (text(s, "label"), dur(now - num(s, "at"))) for s in steps) or "-"
        conflict = r.get("conflict")
        if narrow:
            return [
                "작업 %s · %s" % (text(r, "title") or "-", text(r, "stage") or "-"),
                "파일 %s%s" % (text(r, "file") or "-", " [충돌]" if conflict else ""),
                "경과 %s · 최근 %s" % (elapsed(r, now), ago(r, now)),
                "활동 " + recent,
            ]
        return [
            "%s · %s · %s · %s" % (text(r, "title") or "-", ROLE.get(r.get("role"), text(r, "role")),
                                  model(r) or "모델 미상", STATE.get(r.get("state"), "미상")),
            "단계 %s · 파일 %s%s" % (text(r, "stage") or "-", text(r, "file") or "-", " · 충돌: 같은 파일을 동시에 수정 중" if conflict else ""),
            "토큰 입력 %s 출력 %s · 비용(추정) %s · 경과 %s · 최근 %s" % (
                i, o, "$%.4f" % r["cost"] if r.get("cost") is not None else "-",
                elapsed(r, now), ago(r, now) + " 전" if num(r, "updated") else "-"),
            "최근 활동: " + recent,
        ]

    def draw_detail(self, r, y, W, now, k, sep, narrow):
        if sep:
            self.put(y, "─" * W, curses.A_DIM)
            y += 1
        for n, s in enumerate(self.detail(r, W, now, narrow)[:k]):
            self.put(y + n, fit(s if sep else ("▸ " if n == 0 else "  ") + s, W))

    def status(self, now, mono, W):
        """임시 메시지 > 갱신 실패(오류) > 스냅샷 경고 순으로 한 줄에 표시."""
        red, yellow = self.colors.get(3, 0) | curses.A_BOLD, self.colors.get(2, 0)
        if self.msg and mono < self.msg_until:
            return fit(self.msg, W), curses.A_BOLD
        if self.err:
            age = " (%s 전 기준)" % dur(now - self.ok_at) if self.ok_at else ""
            return fit("오류: 갱신 실패, 이전 목록을 표시 중%s" % age if self.ok_at else "오류: 목록을 불러오지 못했습니다", W), red
        if self.issues:
            return fit("경고 %d건: %s" % (len(self.issues), self.issues[0]), W), yellow
        return " " * W, 0

    def loop(self):
        self.scr.timeout(100)
        while True:
            now, mono = time.time(), time.monotonic()
            self.poll(mono)
            if self.dirty or int(now) != self.sec:  # 경과 시간 갱신용 1초 틱
                self.draw(now)
                curses.doupdate()
                self.sec, self.dirty = int(now), False
            k = self.scr.getch()
            if k in (ord("q"), ord("Q")):
                return
            if k != -1:
                self.key(k)


def watch(project, snapshot, focus):
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise RuntimeError("터미널(TTY)에서만 실행할 수 있습니다")
    try:
        locale.setlocale(locale.LC_ALL, "")
    except locale.Error:
        pass
    try:
        curses.wrapper(lambda scr: Board(scr, project, snapshot, focus).loop())
    except KeyboardInterrupt:
        pass
