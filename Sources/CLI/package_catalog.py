"""Profile views of the same local package receipts; network checks are explicit."""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import baseline
import development_packages as dev
import ops
import workbench as w
from workbench import require

GCM = 'git-credential-manager'
AGY = 'antigravity-cli'
ANTIGRAVITY = 'antigravity'
# Explicit development-only selections, never part of automatic environment setup.
DESKTOP_APPS = {
    ANTIGRAVITY: ('Antigravity', 'Google Antigravity · 응용 프로그램에서 실행'),
    'visual-studio-code': ('Visual Studio Code', '개발 · 코드 편집'),
    'zed': ('Zed', '개발 · 코드 편집과 협업'),
    'arduino-ide': ('Arduino IDE', '임베디드 · 보드 개발'),
    'iina': ('IINA', '영상 · 재생 확인'),
    'obs': ('OBS', '영상 · 화면 녹화와 방송'),
    'shotcut': ('Shotcut', '영상 · 편집'),
    'blender': ('Blender', '3D 모델링과 애니메이션'),
    'flowvision': ('FlowVision', '이미지 · 열람'),
    'upscayl': ('Upscayl', '이미지 · 확대'),
    'inkscape': ('Inkscape', '이미지 · SVG 편집'),
    'zotero': ('Zotero', '법률·연구 · 원문과 출처 관리'),
    'libreoffice': ('LibreOffice', '공공데이터 · 문서와 표 편집'),
    'figcraft': ('FigCraft', '화면 설계와 시안'),
    'photocraft': ('PhotoCraft', '이미지 · 보정'),
    'vectorcraft': ('VectorCraft', '이미지 · 벡터 편집'),
    'cadcraft': ('CADCraft', '설계 · CAD 도면'),
    'effectcraft': ('EffectCraft', '영상 · 합성'),
    'anicraft': ('AniCraft', '영상 · 애니메이션'),
    'soundcraft': ('SoundCraft', '음향 · 편집'),
    'texturecraft': ('TextureCraft', '3D · 텍스처'),
}
DEVELOPMENT_CASKS = (AGY, *DESKTOP_APPS)
GCM_BIN = Path('/usr/local/bin') / GCM
PROFILES = {'personal':'개발', 'si':'실행', 'public':'운영'}
VERBS = {'install':'설치', 'update':'업데이트', 'remove':'제거', 'repair':'기록 복구'}
NOTES = {'git-lfs':'LFS 저장소 사용 시 필수 · 대용량 파일 전송', 'git-delta':'Git 변경 비교 · delta',
         'glab':'GitLab CLI', 'gh':'GitHub CLI', 'lazygit':'터미널 Git 관리', 'sourcetree':'그래픽 Git 관리',
         AGY:'Google Antigravity CLI · 터미널에서 agy 실행 · Homebrew로 업데이트',
         **{key: note for key, (_, note) in DESKTOP_APPS.items()},
         GCM:'Git 인증 도우미 · Git 인증 설정이 변경될 수 있습니다.'}


def policy(profile):
    require(profile in PROFILES, '환경을 확인하세요.')
    root = baseline.policy_root()
    profiles, _ = baseline.load('maru-install-v1.json', root)
    standards, _ = baseline.load('maru-standards-v1.json', root)
    for key, names in profiles.items():
        baseline.validate(names, baseline.PACKAGES)
        baseline.validate(standards[key]['required'], names)
        if key in ('personal', 'si'):
            profiles[key] = names + [GCM]
    profiles['personal'] = list(dict.fromkeys([*profiles['personal'], *DEVELOPMENT_CASKS, *dev.CATEGORY]))
    return root, profiles, standards


def cask_version(name):
    folder = w.BREW.parent.parent/'Caskroom'/name
    if not folder.is_dir():
        return ''
    versions = [p.name for p in folder.iterdir() if not p.name.startswith('.') and p.is_dir()]
    return versions[0] if len(versions) == 1 else ''


def development_target(name):
    return w.BREW.parent/'agy' if name == AGY else Path('/Applications')/(DESKTOP_APPS[name][0]+'.app')


def cask_info(root, name):
    version = cask_version(name)
    if name in (GCM, AGY):
        target = GCM_BIN if name == GCM else development_target(name)
        path = shutil.which(target.name) or (str(target) if target.is_file() else '')
        declaration = None if isinstance(root, w.BundledProfile) else root/'Brewfile.optional'
        declared = name == AGY or (not isinstance(root, w.BundledProfile) and declaration.is_file() and not declaration.is_symlink() and
                    f'cask "{name}"' in declaration.read_text().splitlines())
        record = w.read_receipt(ops.cask_record(name), cask=True)
        if record == {}:
            status = '설치 확인 불가'
        elif record is not None:
            owned = (version and path == str(target) and os.access(target, os.X_OK) and
                     record['file'] == w.fingerprint(target))
            status = 'MARU 관리' if owned else '설치 기록 확인 필요'
        elif path or os.path.lexists(target) or (w.BREW.parent.parent/'Caskroom'/name).exists():
            status = '외부 관리'
        else:
            status = '설치 가능' if w.BREW.is_file() else 'Homebrew 필요'
    elif name in DESKTOP_APPS:
        target = development_target(name)
        declared = True
        path = next((str(p) for p in (target, w.HOME/'Applications'/target.name)
                     if (p/'Contents/Info.plist').is_file()), '')
        record = w.read_receipt(ops.cask_record(name), cask=True)
        if record == {}:
            status = '설치 확인 불가'
        elif record is not None:
            owned = (version and path == str(target) and not target.is_symlink() and
                     record['file'] == w.fingerprint(target/'Contents/Info.plist'))
            status = 'MARU 관리' if owned else '설치 기록 확인 필요'
        elif path or os.path.lexists(target) or os.path.lexists(w.HOME/'Applications'/target.name) or os.path.lexists(w.BREW.parent.parent/'Caskroom'/name):
            status = '외부 관리'
        else:
            status = '설치 가능' if w.BREW.is_file() else 'Homebrew 필요'
    else:
        target = ops.cask_path(name)
        path = next((str(p) for p in (target, w.HOME/'Applications'/target.name)
                     if (p/'Contents/Info.plist').is_file()), '')
        declared = ops.declared(root, name)
        status = ops.cask_state(name)
    if status == '설치 가능' and not declared:
        status = '선언 없음'
    return dict(id=name, status=status, declared=declared, version=version, target=str(target), path=path)


def describe(context, profile, name, declarations=None, inventory=None):
    root, profiles, standards = context
    require(name in profiles[profile], '이 환경의 패키지가 아닙니다.')
    shared = [PROFILES[key] + ('(필수)' if name in standards[key]['required'] else '')
              for key in PROFILES if name in profiles[key]]
    required = name in standards[profile]['required']
    if name in dev.EXTRA:
        row = (inventory or dev.Inventory()).describe(name, cask_version(name))
        row.update(shared=shared, required=required)
        return row
    cask = name in ops.CASKS or name == GCM or name in DEVELOPMENT_CASKS
    base = root or w.BASE
    row = cask_info(base, name) if cask else w.inspect(base, name, declarations)
    path, status = row['path'], row['status']
    manager = 'mise' if name == 'omp' else 'brew'
    source = manager
    if path:
        resolved = Path(path).resolve()
        if w.CELLAR/name in resolved.parents:
            row['version'] = resolved.relative_to(w.CELLAR/name).parts[0]
        elif resolved.is_relative_to('/usr/bin') or resolved.is_relative_to('/System'):
            source = 'system'
        elif 'mise' in resolved.parts and 'installs' in resolved.parts:
            source = 'mise'
        elif not (cask and row['version'] and path == row['target']):
            source = 'external'
    elif name == 'git' and Path('/usr/bin/git').is_file():
        row['path'], source = '/usr/bin/git', 'system'
    unknown = (status == '설치 확인 불가' or
               (status == '설치 기록 확인 필요' and not (name == 'omp' and path and row['version'])) or
               (status == '외부 관리' and not path) or
               bool(path and (not cask or name in (GCM, AGY)) and name not in w.PLUGINS and not os.access(path, os.X_OK)))
    if unknown and not path:
        source = 'external'
    state = 'unknown' if unknown else 'installed' if path else 'missing'
    actions = []
    if root and (name == 'omp' or w.BREW.is_file()):
        if row['declared']:
            if status == '설치 가능':
                actions.append('install')
            elif status in ('MARU 관리', 'Homebrew 관리') and not unknown:
                actions.append('update')
            elif name == 'omp' and status == '설치 기록 확인 필요':
                actions.append('repair')
        if status == 'MARU 관리' and name not in w.REQUIRED and not unknown:
            actions.append('remove')
    row.update(source=source, state=state, shared=shared, required=required,
               actions=actions, kind='cask' if cask else 'mise' if name == 'omp' else 'formula',
               note=('macOS 기본 Git 유지 · 설치 상태는 Homebrew Git 기준입니다.'
                     if name == 'git' and not path and source == 'system' else NOTES.get(name, '')),
               latest='', outdated=False)
    return row


def check_updates(rows):
    warnings = []
    for kind, collection in (('formula', 'formulae'), ('cask', 'casks')):
        selected = {r['id']:r for r in rows if r['kind'] == kind and
                    (r['source'] == 'brew' or 'install' in r['actions'])}
        if not selected or not w.BREW.is_file():
            continue
        try:
            data = json.loads(w.run(w.BREW, 'info', '--json=v2', '--'+kind, *selected))
            for info in data[collection]:
                row = selected.get(info['name' if kind == 'formula' else 'token'])
                if row:
                    latest = info['versions']['stable'] if kind == 'formula' else info['version']
                    if kind == 'formula' and info.get('revision'):
                        latest += '_' + str(info['revision'])
                    row.update(latest=latest or '', outdated=bool(info.get('outdated')))
        except (OSError, ValueError, KeyError, TypeError):
            warnings.append('Homebrew '+kind+' 버전 확인 실패')
    for row in rows:
        if row['id'] == 'omp' and row['source'] == 'mise' and shutil.which('mise'):
            try:
                latest = w.mise('latest', w.OMP)
                current = row['version']
                newer = bool(current) and tuple(map(int, latest.split('.'))) > tuple(map(int, current.split('.')))
                row.update(latest=latest, outdated=newer)
            except (OSError, ValueError):
                warnings.append('mise 버전 확인 실패')
    return warnings


def preview(context, profile, action, name, applying=False):
    row = describe(context, profile, name)
    require(action in row['actions'], '현재 상태에서 변경할 수 없습니다. 설치 상태를 다시 확인하세요.')
    lines = ['공유 환경: ' + ', '.join(row['shared']), row['target']]
    if row['version']:
        lines.append('현재 버전: ' + row['version'])
    if action == 'remove':
        if row['kind'] == 'formula' and not applying:
            w.removal_check(name)
        lines.append('이 Mac에서 제거하므로 공유 환경에서도 사용할 수 없습니다. 프로젝트는 삭제하지 않습니다.')
        if name in ('git-lfs', 'git-delta'):
            lines.append('해당 도구를 참조하는 Git 설정과 저장소 작업에 영향을 줍니다.')
    if name == 'omp':
        lines.append('공식 최신 Apple Silicon 파일 해시와 기존 경로가 일치할 때만 기록을 복구합니다.'
                     if action == 'repair' else 'MARU 전용 mise 설치와 ~/.local/bin/omp 연결을 변경합니다.')
    else:
        verb = {'install':'install', 'update':'upgrade', 'remove':'uninstall'}[action]
        lines.append(f"brew {verb} --{row['kind']} {name}")
        if action != 'remove':
            lines.append('Homebrew가 제공하는 버전과 필요한 의존성을 설치합니다.')
    if name == GCM:
        lines.append('터미널에서 관리자 승인이 필요하며 Git 인증 설정이 변경될 수 있습니다. 완료 후 새로고침하세요.')
    receipt = ops.cask_record(name) if row['kind'] == 'cask' else w.receipt(name)
    proof = w.fingerprint(receipt) if receipt.is_file() else None
    return dict(message='\n'.join(lines), token=ops.digest([str(context[0]), profile, action, row, proof]))


def change_cask(root, action, name):
    if name in ops.CASKS and action != 'update':
        ops.cask_change(root, action, name)
        return
    op = {'install':'install', 'update':'upgrade', 'remove':'uninstall'}[action]
    target = development_target(name) if name in DEVELOPMENT_CASKS else GCM_BIN if name == GCM else ops.cask_path(name)
    path = target if name in (GCM, AGY) else target/'Contents/Info.plist'
    record = ops.cask_record(name)
    env = dict(os.environ, HOMEBREW_NO_INSTALL_CLEANUP='1', HOMEBREW_NO_AUTOREMOVE='1')
    flags = ['--greedy'] if action == 'update' else []
    if name in DESKTOP_APPS and action == 'install':
        flags.append('--appdir='+str(target.parent))
    if name == GCM:
        result = subprocess.run([w.BREW, op, '--cask', *flags, name], cwd=w.HOME, env=env)
        require(result.returncode == 0, 'Git 인증 도우미 변경 실패')
    else:
        w.run(w.BREW, op, '--cask', *flags, name, env=env)
    if action == 'remove':
        require(not os.path.lexists(target), '제거 결과를 확인하세요.')
        record.unlink()
        return
    require(path.is_file() and cask_version(name) and
            (os.access(path, os.X_OK) if name in (GCM, AGY) else not target.is_symlink()), '설치 경로 확인 필요')
    ops.save(record, dict(file=w.fingerprint(path)))


def catalog_rows(context, profile, names):
    declarations, inventory = {}, dev.Inventory()
    result = []
    for key in names:
        row = describe(context, profile, key, declarations, inventory)
        row['label'] = dev.LABELS.get(key) or ops.CASKS.get(key) or DESKTOP_APPS.get(key, (key,))[0]
        row['category'] = dev.CATEGORY.get(key, '기존 개발 도구')
        row['conflict'] = key in dev.NETWORK or (row['state'] == 'unknown' and bool(row['path']))
        result.append(row)
    return result


def selection_context(changing=False):
    root, profiles, standards = policy('personal')
    if not root:
        root = ops.profile_root('personal', changing=changing)
        require(isinstance(root, w.BundledProfile), '연결 상태가 바뀌었습니다. 다시 확인하세요.')
        root = w.BundledProfile('personal', (*root.names, 'bruno', 'dbeaver-community'))
    return root, profiles, standards


def brew_metadata(rows):
    """Review only. Do not update taps or execute instructions from an imported file."""
    result = {}
    for kind, collection, identity, tap in (('formula', 'formulae', 'name', 'homebrew/core'),
                                            ('cask', 'casks', 'token', 'homebrew/cask')):
        names = [row['id'] for row in rows if row['kind'] == kind and row['route'] in ('install', 'terminal')]
        if not names:
            continue
        try:
            infos = json.loads(w.run(w.BREW, 'info', '--json=v2', '--'+kind, *names,
                                     env=dict(os.environ, HOMEBREW_NO_AUTO_UPDATE='1')))[collection]
        except (OSError, ValueError, TypeError, KeyError):
            if len(names) > 1:
                for row in rows:
                    if row['id'] in names:
                        result.update(brew_metadata([row]))
            continue
        for info in infos:
            if info.get('tap') != tap or info.get(identity) not in names:
                continue
            requirements = []
            if kind == 'formula':
                deps = info.get('dependencies', [])
                version = info['versions']['stable']
            else:
                needs = info.get('depends_on', {})
                deps = needs.get('formula', []) + needs.get('cask', [])
                version = info['version']
                for relation, versions in needs.get('macos', {}).items():
                    requirements.append('macOS '+relation+' '+', '.join(versions))
                for arch in needs.get('arch', []):
                    requirements.append(arch['type']+str(arch['bits']))
            size = info.get('size')
            result[info[identity]] = dict(dependencies=deps, release=version, license=info.get('license') or '미확인',
                                          requirements=' · '.join(requirements),
                                          downloadBytes=size if isinstance(size, int) and size > 0 else None)
    return result


def review(context, names):
    require(names and len(names) == len(set(names)), '중복 없이 설치할 항목을 선택하세요.')
    rows = catalog_rows(context, 'personal', names)
    for row in rows:
        key = row['id']
        dependencies = ['mise'] if key == 'omp' else []
        if key in dev.STORE:
            route = 'hold'
            if row['state'] == 'missing':
                mas = w.BREW.parent/'mas'
                resolved = mas.resolve() if mas.is_file() and os.access(mas, os.X_OK) else None
                if resolved and resolved.parent.parent.parent == w.CELLAR/'mas' and resolved.parts[-2:] == ('bin', 'mas'):
                    route = 'store'
                    dependencies = ['mas '+resolved.parent.parent.name]
                else:
                    dependencies = ['mas']
                    row['status'] = 'Homebrew mas 설치 확인 후 다시 검토하세요.'
        elif key == 'omp' and row['status'] == 'mise 필요' and 'mise' in names and row['declared']:
            route = 'install'
        elif 'install' in row['actions'] or (key in dev.EXTRA and row['status'] == '설치 가능'):
            route = 'terminal' if key in dev.ADMIN else 'install'
        else:
            route = 'hold'
        row.update(route=route, dependencies=dependencies, release='', license='미확인')
    metadata = brew_metadata(rows)
    blocked, dependents = [], {}
    for row in rows:
        key = row['id']
        if row['route'] in ('install', 'terminal') and key != 'omp':
            if key not in metadata:
                row.update(route='hold', status='공식 출처·의존성 확인 실패')
            else:
                row.update(metadata[key])
        if row['route'] == 'hold':
            if row['state'] != 'installed':
                blocked.append(key)
        else:
            for dependency in row['dependencies']:
                dependents.setdefault(dependency, []).append(row)

    # Only selected, unsatisfied dependencies block the plan. Homebrew handles unselected ones.
    while blocked:
        dependency = blocked.pop()
        for row in dependents.get(dependency, ()):
            if row['route'] != 'hold':
                row.update(route='hold', status='의존성 보류 · '+dependency)
                blocked.append(row['id'])

    for row in rows:
        # The approved dependency may have been installed earlier in this same run.
        proof = dict(row)
        if row['id'] == 'omp' and row['route'] == 'install':
            proof.pop('status')
            proof.pop('actions')
        root = context[0]
        row['token'] = ops.digest(['bundled' if isinstance(root, w.BundledProfile) else str(root), proof])
    return rows


def install_extra(root, action, name):
    env = dict(os.environ, HOMEBREW_NO_AUTO_UPDATE='1', HOMEBREW_NO_INSTALL_CLEANUP='1', HOMEBREW_NO_AUTOREMOVE='1')
    if name in dev.STORE:
        args = [w.BREW.parent/'mas', 'install', name]
    else:
        args = [w.BREW, 'install', '--'+dev.kind(name), name]
    if name in dev.ADMIN or name in dev.STORE:
        require(subprocess.run(args, cwd=w.HOME, env=env).returncode == 0,
                '승인 거부 또는 설치 보류 · 계정·지역·취득 여부와 관리자 권한을 확인하세요.')
    else:
        w.run(*args, env=env)
    inventory = dev.Inventory()
    result = inventory.describe(name, cask_version(name))
    require(result['state'] == 'installed' and (name in dev.STORE or result['source'] == 'brew'),
            '설치 대상을 확인하지 못했습니다. 설치 상태를 다시 조회하세요.')


def open_terminal(args):
    cmd = shlex.join([str(w.BASE/'maru'), 'package-catalog', 'terminal', *args])
    with tempfile.NamedTemporaryFile(dir=w.STATE, suffix='.command', mode='w', delete=False) as script:
        script.write('#!/bin/sh\n/bin/rm -f "$0"\nexec ' + cmd + '\n')
        os.fchmod(script.fileno(), 0o700)
    w.run('/usr/bin/open', '-a', '/System/Applications/Utilities/Terminal.app', script.name)
    return dict(message='터미널에서 승인하고 완료 후 새로고침하세요.')


def approval_record(name):
    folder = w.STATE/'approvals'
    require(not folder.is_symlink(), '승인 기록 폴더를 확인하세요.')
    return folder/(name+'.json')


def approval(name):
    def unique(pairs):
        data = dict(pairs)
        require(len(data) == len(pairs), '중복된 승인 정보입니다.')
        return data

    try:
        fd = os.open(approval_record(name), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as stream:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return None
            raw = stream.read(4097)
        if len(raw) > 4096:
            return None
        data = json.loads(raw.decode('utf-8'), object_pairs_hook=unique)
    except (OSError, ValueError, RecursionError):
        return None
    if (isinstance(data, dict) and data.keys() == {'id', 'status'}
            and isinstance(data['id'], str) and re.fullmatch('[0-9a-f]{32}', data['id'])
            and data['status'] in ('waiting', 'held', 'completed', 'failed')):
        return data
    return None


def apply_selection(op, name, token):
    manual = name in dev.ADMIN or name in dev.STORE
    if op == 'terminal':
        require(manual and sys.stdin.isatty(), '터미널에서 승인하세요.')
        token, _, request = token.partition('.')
        waiting = dict(id=request, status='waiting')
        require(request and approval(name) == waiting, '이미 처리되었거나 만료된 승인입니다.')
        if name in dev.STORE:
            print('현재 App Store에 로그인했고 해당 지역에서 이미 취득한 앱만 설치하세요. 미취득·구매 필요 시 취소하세요.')
        try:
            approved = input(name+' 설치를 승인하려면 yes 입력: ') == 'yes'
        except (EOFError, KeyboardInterrupt):
            approved = False
    with w.package_change():
        if op == 'terminal':
            require(approval(name) == waiting, '이미 처리되었거나 만료된 승인입니다.')
            ops.save(approval_record(name), dict(id=request, status='held'))
            require(approved, '설치를 보류했습니다.')
        context = selection_context(changing=True)
        step = review(context, [name])[0]
        require(step['route'] != 'hold' and step['token'] == token, '설치 상태나 의존성이 변경되었습니다. 다시 검토하세요.')
        if manual and op == 'apply':
            request = uuid.uuid4().hex
            ops.save(approval_record(name), dict(id=request, status='waiting'))
            try:
                result = open_terminal(['personal', 'custom', name, token+'.'+request])
            except (OSError, ValueError):
                ops.save(approval_record(name), dict(id=request, status='failed'))
                raise
            return dict(result, request=request)
        execute = install_extra if name in dev.EXTRA else change_cask if step['kind'] == 'cask' else w.change
        try:
            w.logged_change(context[0], 'install', name, execute)
            if name not in dev.EXTRA:
                result = describe(context, 'personal', name)
                require(result['state'] == 'installed' and result['status'] in ('MARU 관리', 'Homebrew 관리'),
                        '설치 후 대상 확인 실패')
        except (OSError, ValueError):
            if manual and name not in dev.STORE:
                ops.save(approval_record(name), dict(id=request, status='failed'))
            raise
        if manual:
            ops.save(approval_record(name), dict(id=request, status='completed'))
        return dict(message=name+' 설치 확인 완료')


def command(args):
    require(len(args) >= 2, '환경과 작업을 확인하세요.')
    op, profile = args[:2]
    if profile == 'personal':
        if op == 'selection' and len(args) == 2:
            context = selection_context()
            rows = catalog_rows(context, profile, context[1][profile])
            for row in rows:
                if row['id'] in dev.ADMIN or row['id'] in dev.STORE:
                    row['approval'] = approval(row['id'])
            return dict(rows=rows)
        if op == 'review':
            return dict(rows=review(selection_context(), args[2:]))
        if op in ('apply', 'terminal') and len(args) == 5 and args[2] == 'custom':
            return apply_selection(op, args[3], args[4])
    if op in ('list', 'check') and len(args) == 2:
        context = policy(profile)
        rows = catalog_rows(context, profile, context[1][profile])
        warnings = check_updates(rows) if op == 'check' else []
        if not context[0]:
            warnings.append('읽기 전용 · 변경하려면 chezmoi-dotfiles를 연결하세요.')
        return dict(rows=rows, warning=' · '.join(warnings))
    if op == 'preview' and len(args) == 4:
        return preview(policy(profile), profile, *args[2:])
    require(op in ('apply', 'terminal') and len(args) == 5, '미리보기 후 적용하세요.')
    action, name, token = args[2:]
    if op == 'terminal':
        require(name == GCM and sys.stdin.isatty(), '터미널에서 승인하세요.')
    with w.package_change():
        context = policy(profile)
        plan = preview(context, profile, action, name, applying=True)
        require(plan['token'] == token, '상태가 바뀌었습니다. 변경 내용을 다시 확인하세요.')
        if name == GCM and op == 'apply':
            return open_terminal(args[1:])
        execute = change_cask if name in ops.CASKS or name == GCM or name in DEVELOPMENT_CASKS else w.change
        w.logged_change(context[0], action, name, execute)
        return dict(message=name+' '+VERBS[action]+' 완료')


if __name__ == '__main__':
    try:
        result = command(sys.argv[1:])
        print(result['message'] if sys.argv[1] == 'terminal' else json.dumps(result, ensure_ascii=False))
    except (OSError, ValueError, KeyError, TypeError) as error:
        if sys.argv[1:2] == ['apply'] and sys.argv[3:4] == ['custom']:
            sys.exit('설치 실패 · 설치 상태, 공식 출처, 의존성과 권한을 다시 확인하세요.')
        sys.exit(str(error))
