"""Signing policy shared by source updates, the offline installer and release packaging."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

# Public MARU WorkBench Personal Code Signing certificate (DER SHA-256).
_LEAF = "80d6a63714d443d06a8322bbd2e62f3aa7860f3f3d9e874432362a3ae899d4b4"
_REQUIREMENT = ('designated => identifier "local.maru.workbench" and certificate leaf = '
                'H"fa0c3403b8a58f21aa4c3ce724ba94d19eb4c3bd"')
_HELPERS = {"MaruLabRunner", "MaruKeyStore", "MaruDocPDF", "MaruNextTask"}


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
