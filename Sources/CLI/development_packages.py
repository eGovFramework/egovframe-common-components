"""Development-only package identities. Never derive an install target from imported data."""
import ctypes as ct
from functools import cached_property
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
from xml.parsers.expat import ExpatError

import workbench as w

GROUPS = {
    '개발·터미널': 'mas herdr ghostty bruno dbeaver-community',
    'AI 앱·CLI': 'chatgpt claude claude-code codex',
    '브라우저': 'google-chrome aside tor-browser',
    '3D·회로·임베디드': 'blender cadcraft kicad gcc-arm-embedded',
    '디자인': 'figma figcraft photocraft vectorcraft',
    '영상·이미지': 'effectcraft obs iina flowvision upscayl',
    '문서·지식 관리': 'hancom-word microsoft-word microsoft-excel microsoft-powerpoint obsidian',
    '보안·네트워크': 'adguard lulu protonvpn proton-pass',
    '클라우드·메일': 'google-drive proton-drive proton-mail',
    '협업·메신저': 'discord telegram zoom',
    '시스템·생산성': 'raycast forel vorssaint logi-options+ macfuse',
    '가상화·파일 전송': 'parallels transmission',
    '개발 글꼴': 'font-d2coding font-fira-code-nerd-font font-jetbrains-mono-nerd-font font-meslo-lg-nerd-font font-source-code-pro',
    '문서·디자인 글꼴': 'font-ibm-plex-sans-kr font-lato font-montserrat font-noto-sans font-open-sans font-pretendard font-pretendard-gov font-pretendard-std font-roboto font-suit',
    'App Store': '1459809092 6698876601 6739955340 497799835 1265704574 869223134',
}
CATEGORY = {key: group for group, names in GROUPS.items() for key in names.split()}
STORE = {'1459809092': 'Accelerate', '6698876601': 'Folder Preview', '6739955340': 'Markdown Preview',
         '497799835': 'Xcode', '1265704574': '반디집', '869223134': '카카오톡'}
FONTS = {
    'font-d2coding': 'D2Coding', 'font-fira-code-nerd-font': 'FiraCode Nerd Font',
    'font-jetbrains-mono-nerd-font': 'JetBrainsMono Nerd Font', 'font-meslo-lg-nerd-font': 'MesloLGS Nerd Font',
    'font-source-code-pro': 'Source Code Pro', 'font-ibm-plex-sans-kr': 'IBM Plex Sans KR',
    'font-lato': 'Lato', 'font-montserrat': 'Montserrat', 'font-noto-sans': 'Noto Sans',
    'font-open-sans': 'Open Sans', 'font-pretendard': 'Pretendard', 'font-pretendard-gov': 'Pretendard GOV',
    'font-pretendard-std': 'Pretendard Std', 'font-roboto': 'Roboto', 'font-suit': 'SUIT',
}
CLI = {'claude-code': 'claude', 'codex': 'codex', 'mas': 'mas'}
APPS = {
    'chatgpt': 'ChatGPT', 'claude': 'Claude', 'google-chrome': 'Google Chrome', 'aside': 'Aside',
    'tor-browser': 'Tor Browser', 'kicad': 'KiCad/KiCad', 'figma': 'Figma', 'hancom-word': 'HancomOffice HWP',
    'microsoft-word': 'Microsoft Word', 'microsoft-excel': 'Microsoft Excel', 'microsoft-powerpoint': 'Microsoft PowerPoint',
    'obsidian': 'Obsidian', 'adguard': 'AdGuard', 'lulu': 'LuLu', 'protonvpn': 'ProtonVPN',
    'google-drive': 'Google Drive', 'discord': 'Discord', 'telegram': 'Telegram', 'zoom': 'zoom.us',
    'raycast': 'Raycast', 'forel': 'Forel', 'vorssaint': 'Vorssaint', 'logi-options+': 'logioptionsplus',
    'parallels': 'Parallels Desktop', 'transmission': 'Transmission',
}
# Only product receipts count. Shared Microsoft licensing and updater receipts do not.
RECEIPTS = {
    'gcc-arm-embedded': r'arm-gnu-toolchain-.*-arm-none-eabi', 'hancom-word': r'com\.hancom\.office\.hwp\d+\.mac\.general',
    'microsoft-word': r'com\.microsoft\.package\.Microsoft_Word\.app',
    'microsoft-excel': r'com\.microsoft\.package\.Microsoft_Excel\.app',
    'microsoft-powerpoint': r'com\.microsoft\.package\.Microsoft_PowerPoint\.app',
    'adguard': r'com\.adguard\.mac\.adguard-pkg', 'google-drive': r'com\.google\.drivefs\.(arm64|x86_64)',
    'zoom': r'us\.zoom\.pkg\.videomeeting', 'macfuse': r'io\.macfuse\.installer\.components\.core',
}
ADMIN = set(RECEIPTS) | {'logi-options+', 'git-credential-manager'}
NETWORK = {'protonvpn', 'adguard', 'lulu', 'macfuse', 'google-drive', 'parallels', 'logi-options+'}
LABELS = {**APPS, **STORE, **FONTS, 'claude': 'Claude 데스크톱', 'claude-code': 'Claude Code CLI',
          'codex': 'Codex CLI', 'gcc-arm-embedded': 'Arm GNU Toolchain', 'macfuse': 'macFUSE',
          'logi-options+': 'Logi Options+', 'hancom-word': '한컴오피스 한글', 'zoom': 'Zoom'}
EXTRA = set(APPS) | set(STORE) | set(FONTS) | set(CLI) | set(RECEIPTS)
APPLICATIONS = Path('/Applications')


def kind(key):
    return 'mas' if key in STORE else 'formula' if key in ('herdr', 'mas') else 'cask'


def note(key):
    if key in STORE:
        return ('Xcode 전체 앱 · Command Line Tools와 별개입니다. ' if key == '497799835' else '') + 'App Store에서 가격·지역·취득 이력을 확인하세요.'
    if key in NETWORK:
        return 'VPN·네트워크 필터·드라이버 충돌 가능 · 권한 승인 또는 재시동 필요 · 활성화는 시스템 설정에서 직접 진행하세요.'
    if key in ADMIN:
        return '설치 패키지 · 관리자 승인 필요 · 재시동 여부 미확인'
    if key in FONTS:
        return '글꼴 패밀리가 이미 있으면 설치하지 않습니다.'
    return ''


def normalize(text):
    return re.sub('[^a-z0-9]', '', text.casefold())


def families():
    # Query registered families without launching Font Book or reading font files.
    core = ct.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
    fonts = ct.CDLL('/System/Library/Frameworks/CoreText.framework/CoreText')
    fonts.CTFontManagerCopyAvailableFontFamilyNames.restype = ct.c_void_p
    core.CFArrayGetValueAtIndex.restype = ct.c_void_p
    names = ct.c_void_p(fonts.CTFontManagerCopyAvailableFontFamilyNames())
    if not names:
        return None
    try:
        result = set()
        buffer = ct.create_string_buffer(1024)
        for i in range(core.CFArrayGetCount(names)):
            name = ct.c_void_p(core.CFArrayGetValueAtIndex(names, ct.c_long(i)))
            if core.CFStringGetCString(name, buffer, ct.c_long(len(buffer)), 0x08000100):
                result.add(normalize(buffer.value.decode()))
        return result
    finally:
        core.CFRelease(names)


def probe(*args):
    try:
        result = subprocess.run(args, capture_output=True, text=True, errors='replace', timeout=6)
        if not result.returncode:
            return result.stdout.splitlines()
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


def valid_app(path, bundle_id=None):
    info = path/'Contents/Info.plist'
    try:
        if not info.is_file() or info.stat().st_size > 1048576:
            return False
        identifier = plistlib.loads(info.read_bytes()).get('CFBundleIdentifier')
        return identifier == bundle_id if bundle_id else bool(identifier)
    except (OSError, ValueError, AttributeError, plistlib.InvalidFileException, ExpatError):
        return False


class Inventory:
    @cached_property
    def receipts(self):
        return probe('/usr/sbin/pkgutil', '--pkgs')

    @cached_property
    def fonts(self):
        try:
            return families()
        except (OSError, AttributeError):
            return None

    @cached_property
    def store(self):
        query = ' || '.join('kMDItemAppStoreAdamID = '+key for key in STORE)
        paths = probe('/usr/bin/mdfind', query)
        if paths is None:
            return None
        apps = {}
        for path in paths:
            if path.endswith('.app') and valid_app(Path(path)):
                ids = probe('/usr/bin/mdls', '-raw', '-name', 'kMDItemAppStoreAdamID', path)
                if ids and ids[0] in STORE:
                    apps[ids[0]] = path
        return apps

    def locate(self, key):
        """Return target, evidence of installation, and incomplete/conflicting evidence."""
        if key in STORE:
            target = 'App Store · '+key
            path = (self.store or {}).get(key, '')
            names = [STORE[key], {'869223134': 'KakaoTalk', '1265704574': 'Bandizip'}.get(key)]
            occupied = any(os.path.lexists(base/(name+'.app')) for base in (APPLICATIONS, w.HOME/'Applications') for name in names if name)
            return target, path, not path and (occupied or self.store is None)
        if key in FONTS:
            family = FONTS[key]
            aliases = {normalize(family)}
            if key == 'font-meslo-lg-nerd-font':
                aliases.update('meslolg'+suffix+'nerdfont' for suffix in ('s', 'm', 'l', 'sdz', 'mdz', 'ldz'))
            found = any(alias+suffix in (self.fonts or ()) for alias in aliases for suffix in ('', 'mono', 'propo', 'variable'))
            return family, family if found else '', self.fonts is None
        if key in CLI:
            binary = CLI[key]
            target = w.BREW.parent/binary
            path = shutil.which(binary) or (str(target) if target.is_file() and os.access(target, os.X_OK) else '')
            return str(target), path, not path and os.path.lexists(target)
        app = APPS[key]+'.app' if key in APPS else None
        target = APPLICATIONS/app if app else None
        candidates = [target, w.HOME/'Applications'/app] if app else []
        bundle_id = None
        if key == 'kicad':
            bundle_id = 'org.kicad.kicad'
            candidates.append(w.HOME/'Applications'/target.name)
        if key == 'macfuse':
            candidates.append(Path('/Library/Filesystems/macfuse.fs'))
        if key == 'gcc-arm-embedded':
            candidates.append(w.BREW.parent/'arm-none-eabi-gcc')
        path = next((str(p) for p in candidates if p.suffix == '.app' and valid_app(p, bundle_id)), '')
        occupied = any(os.path.lexists(p) for p in candidates)
        if key in RECEIPTS:
            receipt = next((r for r in self.receipts or () if re.fullmatch(RECEIPTS[key], r)), '')
            return str(target or LABELS[key]), receipt or path, not receipt and (self.receipts is None or occupied or bool(path))
        return str(target), path, not path and occupied

    def describe(self, key, version):
        target, path, limited = self.locate(key)
        store = key in STORE
        cellar = w.CELLAR/key if key == 'mas' else w.BREW.parent.parent/'Caskroom'/key
        installed = os.path.lexists(cellar)
        if key == 'mas' and path and cellar in Path(path).resolve().parents:
            version = Path(path).resolve().relative_to(cellar).parts[0]
        if limited or (not path and installed):
            state, status = 'unknown', '확인 제한 · 기존 설치 또는 기록 확인 필요'
            if path and key in RECEIPTS:
                status = '확인 제한 · 앱 있음 · 제품 설치 영수증 미확인'
        elif path:
            state, status = 'installed', 'App Store 관리' if store else 'Homebrew 관리' if version and (key not in CLI or path == target) else '외부 관리'
        else:
            state, status = 'missing', '스토어 승인 대기' if store else '설치 가능' if w.BREW.is_file() else 'Homebrew 필요'
        source = 'App Store' if store else 'external' if status == '외부 관리' or (path and not version) else 'brew'
        return dict(id=key, target=target, path=path, declared=True, status=status, version=version,
                    source=source, state=state, actions=[], kind=kind(key), note=note(key), latest='', outdated=False)
