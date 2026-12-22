"""Build a reviewable stable candidate from a commit, never from the working copy."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def version(data):
    info = plistlib.loads(data)
    number = info['CFBundleShortVersionString']
    if info['CFBundleIdentifier'] != 'local.maru.workbench' or not re.fullmatch(r'\d+\.\d+\.\d+', number):
        raise SystemExit('MARU WorkBench 정식판만 비교할 수 있습니다.')
    return {'version': number, 'build': int(info['CFBundleVersion'])}


def verified_zip(path):
    digest = sha256(path)
    if Path(str(path) + '.sha256').read_text().strip() != f'{digest}  {path.name}':
        raise SystemExit(f'체크섬 불일치: {path.name}')
    with zipfile.ZipFile(path) as archive:
        meta = version(archive.read(f'{path.stem}/MARU WorkBench.app/Contents/Info.plist'))
    return dict(meta, sha256=digest)


def require_upgrade(old, new):
    def parts(meta):
        return tuple(map(int, meta['version'].split('.')))
    if new['build'] <= old['build'] or parts(new) <= parts(old):
        raise SystemExit('직전 정식판보다 버전과 빌드 번호가 모두 높아야 합니다.')


def main():
    previous = Path(os.getenv('PREVIOUS', '')).resolve()
    if not previous.is_file() or not Path(str(previous) + '.sha256').is_file():
        raise SystemExit('PREVIOUS에 직전 정식 ZIP을 지정하고 옆에 .sha256 파일을 두세요.')
    old = verified_zip(previous)
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    candidates = ROOT / 'build/candidates'
    candidates.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=candidates) as folder:
        repo = Path(folder) / 'source'
        subprocess.run(['git', 'clone', '--quiet', '--shared', '--no-checkout', ROOT, repo], check=True)
        subprocess.run(['git', 'switch', '--quiet', '--detach', revision], cwd=repo, check=True)
        new = version((repo / 'Resources/Info.plist').read_bytes())
        require_upgrade(old, new)
        target = candidates / f"{new['version']}-{new['build']}-{revision[:12]}"
        if target.exists() or target.is_symlink():
            raise SystemExit(f'같은 후보가 이미 있습니다: {target.name}')
        env = {**os.environ, 'PREVIOUS': str(previous), 'MARU_UI_REVIEW': '1'}
        # Nested make must not inherit variable assignments from the invoking tree.
        for key in ('MAKEFLAGS', 'MFLAGS', 'MAKEOVERRIDES', 'MAKELEVEL'):
            env.pop(key, None)
        checks = ['swift test', 'make test-session', 'make check', 'make upgrade-check']
        for command in checks:
            subprocess.run(command.split(), cwd=repo, env=env, check=True)
        archive = repo / f"build/MARU-WorkBench-{new['version']}-arm64.zip"
        current = verified_zip(archive)
        if old != verified_zip(previous) or any(current[k] != v for k, v in new.items()):
            raise SystemExit('검사 중 설치 파일이 달라졌습니다.')
        output = Path(folder) / 'candidate'
        images = output / 'ui-review'
        images.mkdir(parents=True)
        for name in ('compact', 'projects', 'detail', 'security', 'search'):
            (repo / 'build/ui-review' / f'{name}.png').rename(images / f'{name}.png')
        for path in (archive, Path(str(archive) + '.sha256')):
            path.rename(output / path.name)
        signature = subprocess.check_output(
            ['/usr/bin/codesign', '--display', '--verbose=2', repo / 'MARU WorkBench.app'],
            stderr=subprocess.STDOUT, text=True)
        manifest = {
            'schema': 1, 'commit': revision, 'previous': old, 'candidate': current,
            'created_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(),
            'swift': subprocess.check_output(['swift', '--version'], text=True).splitlines()[0],
            'signing': 'ad-hoc' if 'Signature=adhoc' in signature.splitlines() else 'identity',
            'notarized': bool(env.get('MARU_NOTARY_PROFILE')), 'passed': checks,
            'review': 'pending',
            'files': {str(p.relative_to(output)): sha256(p) for p in sorted(output.rglob('*')) if p.is_file()},
        }
        (output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        output.rename(target)
        print(f'후보 생성 · 수동 검토 필요: {target}')


if __name__ == '__main__':
    main()
