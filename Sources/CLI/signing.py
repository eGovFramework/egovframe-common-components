"""Signing policy shared by source updates, the offline installer and release packaging."""
from contextlib import contextmanager, closing
import fcntl
import hashlib
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

# Public MARU WorkBench Personal Code Signing certificate (DER SHA-256).
_LEAF = "80d6a63714d443d06a8322bbd2e62f3aa7860f3f3d9e874432362a3ae899d4b4"
_REQUIREMENT = ('designated => identifier "local.maru.workbench" and certificate leaf = '
                'H"fa0c3403b8a58f21aa4c3ce724ba94d19eb4c3bd"')
_HELPERS = {"MaruLabRunner", "MaruKeyStore", "MaruDocPDF", "MaruNextTask", "MaruNodeProbe"}


@contextmanager
def node_access(root, *, replacing=False):
    """Never replace the CLI while a node operation is running or its result is uncertain."""
    folder = root / "observations"
    if replacing and not os.path.lexists(folder):
        yield
        return
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(folder, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)
    try:
        if os.fstat(fd).st_uid != os.getuid():
            raise ValueError("노드 원장 소유자를 확인하세요.")
        try:
            fcntl.flock(fd, (fcntl.LOCK_EX if replacing else fcntl.LOCK_SH) | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("기기 조사·복원 또는 앱 교체 중입니다. 종료 후 다시 확인하세요.")
        path = folder / "history.sqlite"
        if path.is_symlink():
            raise ValueError("노드 원장 경로를 확인하세요.")
        if replacing and path.exists():
            try:
                with closing(sqlite3.connect(path.absolute().as_uri()+"?mode=ro",uri=True)) as db:
                    if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='node_version'").fetchone():
                        if db.execute("SELECT version FROM node_version").fetchall() != [(1,)]:
                            raise ValueError("노드 원장 판본이 다릅니다. 호환성을 확인하고 교체하세요.")
                        if db.execute("SELECT 1 FROM node_operations WHERE state NOT IN ('completed','failed','aborted','revoked') LIMIT 1").fetchone():
                            raise ValueError("미종결 노드 요청이 있습니다. 영수증에서 결과를 먼저 대조하세요.")
            except sqlite3.Error as error:
                raise ValueError("노드 원장을 확인하지 못해 앱 교체를 중단합니다.") from error
        yield
    finally:
        os.close(fd)


def require_personal_key():
    if os.environ.get("MARU_SIGN_IDENTITY"):
        raise ValueError("정식 배포와 소스 업데이트는 MARU_SIGN_IDENTITY를 해제한 후 진행하세요.")
    cert = Path.home() / "Library/Application Support/MARU WorkBench/signing/personal.cer"
    if (cert.parent.is_symlink() or cert.is_symlink() or not cert.is_file()
            or hashlib.sha256(cert.read_bytes()).hexdigest() != _LEAF):
        raise ValueError("기존 MARU 개인 서명 인증서(personal.cer)를 확인하세요. 임시 서명으로 대체하지 않습니다.")
    # build.sh also checks ownership and the matching private key in Keychain.


def _codesign(path, *args):
    result = subprocess.run(["/usr/bin/codesign", *args, path], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f"{path.name} 서명 검증 실패: {result.stderr.strip()[-500:]}")
    return result


def _identity(path):
    _codesign(path, "--verify", "--deep", "--strict")
    with tempfile.TemporaryDirectory() as temp:
        display = _codesign(path, "-dvr-", "--extract-certificates=" + temp + "/cert")
        leaf = Path(temp) / "cert0"
        if leaf.is_file():
            fingerprint = hashlib.sha256(leaf.read_bytes()).hexdigest()
        elif "Signature=adhoc" in display.stderr.splitlines():
            fingerprint = None
        else:
            raise ValueError(f"{path.name}의 서명 인증서를 읽을 수 없습니다.")
    return fingerprint, display.stdout.strip()


def verify_release(app, *, installed=False):
    """Only the existing installation may predate personal signing or newer helpers."""
    if app.is_symlink() or not app.is_dir():
        raise ValueError("정식 앱 경로를 확인하세요.")
    leaf, requirement = _identity(app)
    if not (installed and leaf is None):
        if leaf != _LEAF or requirement != _REQUIREMENT:
            raise ValueError("기존 MARU 개인 서명 인증서 또는 앱 식별 조건과 일치하지 않습니다.")
    helpers = app / "Contents/Helpers"
    if helpers.is_symlink():
        raise ValueError("앱 헬퍼 경로를 확인하세요.")
    if installed and not helpers.exists():
        return
    entries = list(helpers.iterdir())
    if not installed and {p.name for p in entries} != _HELPERS:
        raise ValueError("정식 앱의 헬퍼 구성을 확인하세요.")
    for helper in entries:
        if helper.is_symlink() or not helper.is_file() or not os.access(helper, os.X_OK):
            raise ValueError(f"{helper.name} 헬퍼 경로를 확인하세요.")
        if _identity(helper)[0] != leaf:
            raise ValueError(f"{helper.name}의 서명 인증서가 앱과 일치하지 않습니다.")
        if helper.name == "MaruNodeProbe":
            _codesign(helper, "--verify", "--strict", '-R=identifier "local.maru.workbench.node"')


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--preflight"]:
            require_personal_key()
        elif len(sys.argv) == 3 and sys.argv[1] == "--verify":
            verify_release(Path(sys.argv[2]))
        else:
            sys.exit("signing.py --preflight | --verify <app>")
    except (ValueError, OSError) as error:
        sys.exit(str(error))
