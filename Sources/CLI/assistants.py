"""Explicit handoff only. Never put user text in URLs, arguments or reports."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import local_ai
from workbench import require

APPS = {
    'muse': dict(label='Muse', app='Muse', bundles=('com.meta.endo',),
                 web='https://muse.ai/', download='https://ai.meta.com/muse/download/',
                 guide='Meta 계정으로 시작하세요. 파일·메시지 접근은 필요한 범위만 허용하세요.'),
    'dots': dict(label='ChatGPT dots', app='ChatGPT', bundles=('com.openai.codex','com.openai.chat'),
                 web='https://chatgpt.com/dots', download='https://chatgpt.com/download/',
                 guide='웹에서 dot을 만들거나 최신 ChatGPT 앱에서 dot을 선택하세요. 컴퓨터 연결과 작업 권한은 별도로 설정합니다.'),
    'duet': dict(label='Claude Duet', app='Claude Duet', bundles=('com.anthropic.aibo.macOS',),
                 web='https://claude.ai/duet', download='https://claude.com/product/claude-duet',
                 guide='일반 Claude와 다른 앱입니다. Mac 앱은 Apple Silicon 및 macOS 26.5 이상이 필요합니다. 계정 요금제와 조직 허용 여부를 확인하세요.')
}
ROOTS = (Path('/Applications'),Path.home()/'Applications')


def app_info(key):
    spec = APPS[key]
    for root in ROOTS:
        path = root/(spec['app']+'.app')
        try:
            if path.is_symlink() or not path.is_dir():
                continue
            with (path/'Contents/Info.plist').open('rb') as src:
                info = plistlib.load(src)
            if not isinstance(info,dict) or info.get('CFBundleIdentifier') not in spec['bundles']:
                continue
            # macOS uses the bundle stem when CFBundleExecutable is absent.
            exe = info.get('CFBundleExecutable',path.stem)
            if not isinstance(exe,str) or '/' in exe:
                continue
            binary = path/'Contents/MacOS'/exe
            if binary.is_file() and os.access(binary,os.X_OK):
                version = info.get('CFBundleShortVersionString') or info.get('CFBundleVersion')
                return path, info['CFBundleIdentifier'], version if isinstance(version,str) and version.isprintable() else ''
        except (OSError,ValueError,plistlib.InvalidFileException):
            continue
    return None, '', ''


def installed(key):
    return app_info(key)[0]


def permission():
    # Reuse the personal-profile and offline gates without contacting a service.
    local_ai.allowed('http://127.0.0.1:8080/v1')


def status():
    restriction = ''
    try:
        permission()
    except (ValueError,OSError) as exc:
        restriction = str(exc)
    services = []
    for key,spec in APPS.items():
        path,bundle,version = app_info(key)
        services.append(dict(id=key,label=spec['label'],guide=spec['guide'],web=spec['web'],
                             download=spec['download'],installed=bool(path),bundle=bundle,version=version))
    return dict(restriction=restriction,services=services)


def launch(key,mode,text=None):
    require(key in APPS and mode in ('web','app','download'),'비서와 실행 방식을 확인하세요.')
    permission()
    spec = APPS[key]
    target = installed(key) if mode=='app' else spec[mode]
    require(target,'Mac 앱을 확인할 수 없습니다. 공식 웹을 이용하세요.')
    if text is not None:
        import lab_search
        require(mode!='download' and text.strip() and len(text.encode())<=8192,'요청은 비어 있지 않은 8 KiB 이하 텍스트여야 합니다.')
        lab_search.clean(text)
        require(subprocess.run(['/usr/bin/pbcopy'],input=text.encode(),env={'LC_CTYPE':'UTF-8'}).returncode==0,
                '클립보드에 복사하지 못했습니다.')
    require(subprocess.run(['/usr/bin/open',str(target)],stderr=subprocess.DEVNULL).returncode==0,
            '대상을 열지 못했습니다.'+(' 요청은 클립보드에 남아 있습니다.' if text is not None else ''))
    return '요청을 복사했습니다. 비서에서 붙여넣고 직접 전송하세요.' if text is not None else '열기 요청을 보냈습니다. 로그인과 권한은 해당 서비스에서 확인하세요.'


def main(args):
    if args==['status']:
        return json.dumps(status(),ensure_ascii=False)
    require(len(args)==3 and args[0] in ('open','handoff'),'maru assistants status | open|handoff muse|dots|duet app|web|download')
    text = sys.stdin.buffer.read(8193).decode() if args[0]=='handoff' else None
    return launch(args[1],args[2],text)


if __name__=='__main__':
    try:
        print(main(sys.argv[1:]))
    except (OSError,ValueError) as error:
        sys.exit(str(error))
