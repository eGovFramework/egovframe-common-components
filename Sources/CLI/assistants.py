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
                 docs='https://www.meta.com/help/superintelligence/1331373868832401/',
                 guide='Meta 계정으로 로그인하고 Chat에서 요청을 시작하세요. 새 주제는 별도 대화로 열고, 파일·메시지 접근은 필요한 범위만 허용하세요.'),
    'antigravity': dict(label='Antigravity', app='Antigravity', bundles=('com.google.antigravity',),
                        web='https://antigravity.google.com/', download='https://antigravity.google/download',
                        docs='https://antigravity.google/docs/getting-started',
                        guide='Google 계정으로 로그인하세요. Mac 앱과 Antigravity IDE는 별개입니다. 웹에서 원격 작업을 시작하기 전에 저장소 접근 권한을 확인하세요.'),
    'copilot': dict(label='GitHub Copilot', app='GitHub Copilot', bundles=('com.github.githubapp',),
                    web='https://github.com/copilot', download='https://github.com/features/ai/github-app',
                    docs='https://docs.github.com/en/copilot/get-started/quickstart-copilot-app',
                    guide='웹에서는 Copilot Chat을 이용하세요. Mac 앱에서는 GitHub 로그인 후 조직 정책을 확인하고 필요한 저장소나 폴더만 직접 연결하세요.'),
    'nim': dict(label='NVIDIA NIM', app=None, bundles=(), web='https://build.nvidia.com/',
                docs='https://docs.nvidia.com/nim/',
                guide='NVIDIA Build에서 채팅을 지원하는 모델을 선택하고 체험 화면에 붙여넣으세요. 모델별 이용 조건과 사용량 한도를 확인하세요. API 키는 요청에 입력하지 마세요.'),
    'dots': dict(label='ChatGPT dots', app='ChatGPT', bundles=('com.openai.codex','com.openai.chat'),
                 web='https://chatgpt.com/dots', download='https://chatgpt.com/download/',
                 guide='웹에서 dot을 만들거나 최신 ChatGPT 앱에서 dot을 선택하세요. 컴퓨터 연결과 작업 권한은 별도로 설정합니다.'),
    'duet': dict(label='Claude Duet', app='Claude Duet', bundles=('com.anthropic.aibo.macOS',),
                 web='https://claude.ai/duet', download='https://claude.com/product/claude-duet',
                 guide='일반 Claude와 다른 앱입니다. Mac 앱은 Apple Silicon 및 macOS 26.5 이상이 필요합니다. 계정 요금제와 조직 허용 여부를 확인하세요.')
}
ROOTS = (Path('/Applications'),Path.home()/'Applications')


def app_info(key, *, include_binary=False):
    # The project launcher uses the IDE, not the standalone assistant.
    spec = dict(app='Antigravity IDE', bundles=('com.google.antigravity-ide',)) if key=='antigravity-ide' else APPS[key]
    missing = (None, '', '', None) if include_binary else (None, '', '')
    if not spec['app']:
        return missing
    for root in ROOTS:
        path = root/(spec['app']+'.app')
        try:
            contents = path/'Contents'
            plist = contents/'Info.plist'
            if path.is_symlink() or not path.is_dir() or contents.is_symlink() or plist.is_symlink():
                continue
            with plist.open('rb') as src:
                info = plistlib.load(src)
            if not isinstance(info,dict) or info.get('CFBundleIdentifier') not in spec['bundles']:
                continue
            # macOS uses the bundle stem when CFBundleExecutable is absent.
            exe = info.get('CFBundleExecutable',path.stem)
            if not isinstance(exe,str) or not exe or '/' in exe:
                continue
            binary = contents/'MacOS'/exe
            if not binary.parent.is_symlink() and not binary.is_symlink() and binary.is_file() and os.access(binary,os.X_OK):
                version = info.get('CFBundleShortVersionString') or info.get('CFBundleVersion')
                result = path, info['CFBundleIdentifier'], version if isinstance(version,str) and version.isprintable() else ''
                return (*result,binary) if include_binary else result
        except (OSError,ValueError,plistlib.InvalidFileException):
            continue
    return missing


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
                             download=spec.get('download'),docs=spec.get('docs'),app=spec['app'],
                             installed=bool(path),bundle=bundle,version=version))
    return dict(restriction=restriction,services=services)


def launch(key,mode,text=None):
    require(key in APPS and mode in ('web','app','download','docs') and APPS[key].get(mode),
            '이 비서에서 지원하는 실행 방식을 선택하세요.')
    permission()
    spec = APPS[key]
    target = installed(key) if mode=='app' else spec[mode]
    require(target,'Mac 앱을 확인할 수 없습니다. 공식 웹을 이용하세요.')
    if text is not None:
        import lab_search
        require(mode in ('app','web'),'요청은 앱 또는 웹에서만 전달할 수 있습니다.')
        data = text.encode()
        require(text.strip() and len(data)<=8192,'요청은 비어 있지 않은 8 KiB 이하 텍스트여야 합니다.')
        lab_search.clean(text)
        require(subprocess.run(['/usr/bin/pbcopy'],input=data,env={'LC_CTYPE':'UTF-8'}).returncode==0,
                '클립보드에 복사하지 못했습니다.')
    require(subprocess.run(['/usr/bin/open',str(target)],stderr=subprocess.DEVNULL).returncode==0,
            '대상을 열지 못했습니다.'+(' 요청은 클립보드에 남아 있습니다.' if text is not None else ''))
    return '요청을 복사했습니다. 비서에서 붙여넣고 직접 전송하세요.' if text is not None else '열기 요청을 보냈습니다. 로그인과 권한은 해당 서비스에서 확인하세요.'


def main(args):
    if args==['status']:
        return json.dumps(status(),ensure_ascii=False)
    require(len(args)==3 and args[0] in ('open','handoff'),
            'maru assistants status | open <서비스> app|web|download|docs | handoff <서비스> app|web · 서비스: '+'|'.join(APPS))
    text = sys.stdin.buffer.read(8193).decode() if args[0]=='handoff' else None
    return launch(args[1],args[2],text)


if __name__=='__main__':
    try:
        print(main(sys.argv[1:]))
    except (OSError,ValueError) as error:
        sys.exit(str(error))
