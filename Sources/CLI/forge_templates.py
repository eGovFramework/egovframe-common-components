import hashlib
import os
import stat
import unicodedata
from itertools import islice
from pathlib import Path

MAX_BYTES = 32000   # per-file size limit
MAX_SCAN = 500          # directory entries examined per directory
MAX_ITEMS = 12         # total templates returned
MD_EXT = (".md", ".markdown", ".txt")
FORM_EXT = (".yml", ".yaml")

_GH_PR = "pull_request_template.md"
_SPECS = {
    (True, False): [((".github", "ISSUE_TEMPLATE"), "dir")],
    (True, True): [((), "file"), ((".github",), "file"), (("docs",), "file"),
                   ((".github", "PULL_REQUEST_TEMPLATE"), "dir")],
    (False, False): [((".gitlab", "issue_templates"), "dir")],
    (False, True): [((".gitlab", "merge_request_templates"), "dir")],
}

ADV_OK = "참고: 로컬 파일에서 읽은 텍스트이며 실행되지 않습니다. 붙여넣기 전에 내용을 검토하세요."
ADV_STRIPPED = ADV_OK + " 상단의 프런트매터(메타데이터)는 안전하게 제거되었습니다."
ADV_FORM = ("안내: GitHub 이슈 양식(YAML)은 공식 GitHub 웹 화면에서만 동작합니다. "
            "YAML은 본문으로 사용할 수 없으므로 본문을 비워 두었습니다. 웹에서 이슈를 생성하세요.")


def _walk(repo, parts):
    """Open directory fd, refusing symlinks at every component."""
    try:
        fd = os.open(os.fspath(repo), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    for p in parts:
        try:
            nfd = os.open(p, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        except OSError:
            os.close(fd)
            return None
        os.close(fd)
        fd = nfd
    return fd


def _read(dfd, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_BYTES:
            return None
        with os.fdopen(fd, "rb", closefd=False) as f:
            data = f.read(MAX_BYTES + 1)
        return data if len(data) <= MAX_BYTES else None
    except OSError:
        return None
    finally:
        os.close(fd)


def _has_ctrl(s):
    return any(unicodedata.category(c) == "Cc" and c not in "\n\r\t" for c in s)


def _decode(data):
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return None
    if text.startswith("\ufeff"):
        text = text[1:]
    return None if _has_ctrl(text) else text.replace("\r\n", "\n").replace("\r", "\n")


def _strip_frontmatter(text):
    lines = text.split("\n")
    if lines[0].rstrip() != "---":
        return text, False
    for i, line in enumerate(lines[1:200], 1):
        if line.rstrip() in ("---", "..."):
            return "\n".join(lines[i + 1:]).lstrip("\n"), True
    return "", False  # Never offer malformed metadata as a post body.


def _wanted(name, mode, github, review):
    low = name.lower()
    if low.startswith("."):
        return False
    ext = os.path.splitext(low)[1]
    if mode == "file":
        return low == _GH_PR
    if github and not review:
        return (ext in MD_EXT or ext in FORM_EXT) and low not in ("config.yml", "config.yaml")
    return ext in MD_EXT if github else ext == ".md"


def templates(repo: Path, github: bool, review: bool) -> list:
    github, review = bool(github), bool(review)
    out, seen = [], set()
    for parts, mode in _SPECS[(github, review)]:
        dfd = _walk(repo, parts)
        if dfd is None:
            continue
        try:
            with os.scandir(dfd) as it:
                names = sorted(e.name for e in islice(it, MAX_SCAN)
                               if not e.is_symlink() and e.is_file(follow_symlinks=False))
            for name in names:
                if len(out) >= MAX_ITEMS:
                    break
                try:
                    name.encode("utf-8")
                except UnicodeEncodeError:
                    continue
                if any(unicodedata.category(c).startswith("C") for c in name) or not _wanted(name, mode, github, review):
                    continue
                rel = "/".join(parts + (name,))
                if rel.lower() in seen:
                    continue
                data = _read(dfd, name)
                text = _decode(data) if data is not None else None
                if text is None:
                    continue
                seen.add(rel.lower())
                form = (github and not review and mode == "dir"
                        and os.path.splitext(name.lower())[1] in FORM_EXT)
                if form:
                    body, advisory = "", ADV_FORM
                elif github and name.lower().endswith((".md", ".markdown")):
                    body, cut = _strip_frontmatter(text)
                    advisory = ADV_STRIPPED if cut else ADV_OK
                else:
                    body, advisory = text, ADV_OK
                if not form and not body.strip():
                    continue
                out.append({
                    "id": hashlib.sha256(rel.encode("utf-8") + b"\0" + data).hexdigest(),
                    "path": rel,
                    "title": name,
                    "body": body,
                    "advisory": advisory,
                })
        except OSError:
            pass
        finally:
            os.close(dfd)
    return out
