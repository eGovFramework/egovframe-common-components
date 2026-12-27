"""Read project declarations locally; execute only a freshly approved fixed command."""
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import container_tools as ct
import portfolio
import project_languages
import project_checkout
import project_modules as modules
import project_versions as versions
import runtime
import workbench as w


VERSION = versions.VERSION
CONSTRAINT = r'(?:[~^<>=]{0,2}\s*' + VERSION + r'(?:\.x)?)(?:[, ]+\s*[<>=]{1,2}\s*' + VERSION + r')*'


def compatible(actual, requested):
    state = versions.compare(actual,[requested],'')
    return {'ready':True,'different':False}.get(state)


def regular(folder, name):
    path = folder/name
    return path.is_file() and not path.is_symlink() and path.parent.resolve() == path.parent


def directory(folder, name):
    path = folder/name
    return path.is_dir() and path.resolve() == path


def _developer_dir():
    """Read Apple's active selection, never a project-provided command or PATH shim."""
    if sys.platform != 'darwin':
        return None
    try:
        result = subprocess.run(['/usr/bin/xcode-select','-p'], cwd='/', timeout=2,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None
    path = Path(os.fsdecode(result.stdout.rstrip(b'\n')))
    return path if result.returncode == 0 and path.is_absolute() and path.is_dir() else None


def _apple_tool(root, name):
    if root:
        for base in (root, root/'Toolchains/XcodeDefault.xctoolchain'):
            path = base/'usr/bin'/name
            if path.is_file() and os.access(path,os.X_OK):
                return path
    return None


def swift_compiler_version(text):
    if not text or len(text) > 4096 or re.search(r'dev|beta|snapshot|nightly|preview|prerelease|alpha|\brc\d*\b', text, re.I):
        return ''
    found = set(re.findall(r'(?<![\w-])Swift version (\S+)', text))
    if len(found) != 1:
        return ''
    version = found.pop()
    if not re.fullmatch(r'[0-9]{1,4}\.[0-9]{1,4}(?:\.[0-9]{1,4})?', version):
        return ''
    return version if all(tag == version for tag in re.findall(r'\(swift-([^)\s]*)-RELEASE\)', text)) else ''


def _selected_swift(root):
    # Never execute a repository shim or take compiler options from the user's shell.
    if not root or not re.fullmatch(r'/Library/Developer/CommandLineTools|/Applications/Xcode[^/]*\.app/Contents/Developer', str(root)):
        return ''
    compiler = _apple_tool(root, 'swiftc')
    if not compiler or root.resolve() != root or not compiler.resolve().is_relative_to(root):
        return ''
    try:
        result = subprocess.run(['/usr/bin/swiftc', '--version'], cwd='/', timeout=3,
                                env={'PATH':'/usr/bin:/bin', 'DEVELOPER_DIR':str(root)},
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if result.returncode == 0:
            return swift_compiler_version(result.stdout.decode('utf-8'))
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        pass
    return ''


def _mac_sdk(root):
    if not root:
        return False
    return any((base/'SDKs/MacOSX.sdk/SDKSettings.json').is_file()
               for base in (root, root/'Platforms/MacOSX.platform/Developer'))


def inspect(folder, active=None):
    if active is None:
        try:
            active = runtime.current()
        except (ValueError, OSError, subprocess.TimeoutExpired):
            active = {}
    rows, commands, stack = [], [], []
    digest = hashlib.sha256(os.fsencode(folder))
    java = False
    inherited = {}
    workspaces = []
    inventory = modules.discover(folder,digest)

    @lru_cache(maxsize=1)
    def developer_dir():
        return _developer_dir()

    @lru_cache(maxsize=1)
    def selected_swift():
        return _selected_swift(developer_dir())

    for module in inventory:
        relative = str(module.path.relative_to(folder))
        pins = {}
        for ancestor in module.path.parents:
            if ancestor in inherited:
                pins = inherited[ancestor]
                break
        local, candidates, labels, declared, jvm = _inspect_module(module,relative,active,digest,developer_dir,selected_swift,pins,workspaces)
        inherited[module.path] = declared
        rows.extend(local)
        java |= jvm
        stack.extend(label for label in labels if label not in stack)
        for entry in candidates:
            entry.update(id=str(len(commands)),module=relative)
            if relative!='.':
                entry['kind'] = relative+' · '+entry['kind']
            commands.append(entry)
    blocked = None
    if not project_checkout.linked_stamp(folder, digest):
        blocked = '원본 저장소와 작업 폴더 연결을 확인할 수 없어 실행을 차단했습니다.'
        rows.append(dict(label='워크트리 판본', source='.git', module='.', detail=blocked,
                         state='unknown', required=True, route=0, action='워크트리 연결을 복구하고 다시 진단하세요.',
                         evidence=[dict(file='.git', line=1)]))
    elif any(module.partial for module in inventory):
        blocked = '소스와 테스트를 모두 확인하지 못해 실행을 차단했습니다. 환경 점검에서 탐색 한도, 권한과 테스트 경로의 링크를 확인하세요.'
    if blocked:
        commands.clear()
    fingerprint = digest.digest()
    for entry in commands:
        entry['token'] = hashlib.sha256(fingerprint+json.dumps(entry).encode()).hexdigest()
    required = [row for row in rows if row['required']]
    by_package = {}
    for module in inventory:
        if module.package:
            by_package.setdefault(module.package,[]).append(str(module.path.relative_to(folder)))
    graph = {str(m.path.relative_to(folder)): sorted(path for key in m.dependencies for path in by_package.get(key,()))
             for m in inventory if m.package}
    return dict(rows=rows,java=java,stack=stack,commands=commands,commandBlock=blocked,dependencies=graph,
                required=len(required),ready=sum(row['state']=='ready' for row in required))


def _inspect_module(module,relative,active,digest,developer_dir,selected_swift,inherited,workspaces):
    folder,files,xcode = module.path,module.files,module.xcode
    names = sorted(files)
    rows,commands,stack = [],[],[]
    info = folder.stat()
    digest.update(os.fsencode(folder)+f'{info.st_dev}:{info.st_ino}'.encode())
    cache = {}

    def path(name):
        return name if relative=='.' else relative+'/'+name

    def add(label, source, detail, state='unknown', required=True, route=0, *, evidence=None, action='', **fields):
        if relative!='.' and state=='na':
            return
        source = path(source)
        if module.optional:
            required = False
            detail = '예제 · '+detail
        if not action and state not in ('ready','na'):
            action = {'missing':'프로젝트용 도구 선택 후 재점검','different':'이 작업 폴더의 버전 선택 후 재점검',
                      'configure':'프로젝트 설정 확인 후 재점검'}.get(state,'근거와 요구 조건 확인')
        if action:
            detail += ' · '+action
        rows.append(dict(label=label,source=source,detail=detail,state=state,required=required,route=route,
                         module=relative,evidence=evidence or [dict(file=source,line=1)],action=action,**fields))

    def read(name):
        if name not in cache:
            cache[name] = ''
            if name in files or ('/' in name and regular(folder,name)):
                try:
                    with (folder/name).open('rb') as f:
                        data = f.read(524289)
                    if len(data) > 524288:
                        raise ValueError()
                    cache[name] = data.decode('utf-8-sig')
                    digest.update(os.fsencode(name)+b'\0'+hashlib.sha256(data).digest())
                except (ValueError,OSError):
                    add('선언 확인',name,'UTF-8 일반 파일 · 최대 512 KiB',required=False)
        return cache[name]

    def obj(name):
        if name in files or '/' in name and regular(folder,name):
            try:
                value = json.loads(read(name))
                if isinstance(value,dict):
                    return value
            except (ValueError,RecursionError):
                pass
            add('구성 형식',name,'JSON 객체 확인 필요','configure')
        return {}

    def first(*names):
        return next((n for n in names if n in files),'')

    def suffix(*extensions):
        return next((n for n in names if n.endswith(extensions)), '')

    sources = module.sources
    for name in sorted(module.partial):
        add('소스 폴더',name,'분석 일부 · 탐색 한도, 읽기 권한 또는 테스트 경로의 링크 확인',required=False)

    def nested(*extensions):
        return min((sources[e] for e in extensions if e in sources), default='')

    # A helper script under an existing product manifest does not mandate another runtime.
    declared_root = bool(xcode or first('Package.swift','package.json','pom.xml','build.gradle','build.gradle.kts',
                                        'go.mod','Cargo.toml','CMakeLists.txt','pyproject.toml','requirements.txt',
                                        'composer.json','Gemfile','pubspec.yaml','platformio.ini','meson.build','build.sbt')
                         or suffix('.sln','.slnx','.csproj','.fsproj','.vbproj','.pro'))

    @lru_cache(maxsize=None)
    def executable(name):
        if '/' in name:
            valid = directory(folder,'.venv/bin') and (folder/name).is_file() if name == '.venv/bin/python' else regular(folder,name)
            return folder/name if valid and os.access(folder/name,os.X_OK) else None
        path = shutil.which(name)
        if sys.platform == 'darwin' and name in ('swift','clang','make','xcodebuild') and path == '/usr/bin/'+name:
            return _apple_tool(developer_dir(),name)
        return Path(path) if path else None

    def found(name):
        return executable(name) is not None

    def command(kind, source, *args, require_text=True):
        if not read(source) and require_text:
            return
        available = found(args[0])
        if available:
            target = executable(args[0]).resolve()
            stat = target.stat()
            digest.update(os.fsencode(target)+f':{stat.st_ino}:{stat.st_mtime_ns}'.encode())
        commands.append(dict(kind=kind,source=path(source),argv=args,
                             command=shlex.join(args),available=available))

    pins = {}
    def pin(key,name,value,line=1):
        key = {'nodejs':'node','golang':'go','rustc':'rust'}.get(key,key)
        values = pins.setdefault(key,[])
        if len(values)<16:
            values.append((path(name),line,value.strip()))
        elif len(values)==16:
            values.append((path(name),line,''))
            add('버전 선언',name,'분석 일부 · 중복 선언 한도 초과')

    for name,key in (('.nvmrc','node'),('.node-version','node'),('.java-version','java'),
                     ('.python-version','python'),('.go-version','go'),('.swift-version','swift'),
                     ('.ruby-version','ruby'),('.php-version','php'),('.terraform-version','terraform')):
        if name in files:
            # Match runtime.inspect's comments without guessing between multiple pins.
            values = ((i,line.partition('#')[0].strip()) for i,line in enumerate(read(name).splitlines(),1))
            pins_in_file = ((i,value) for i,value in values if value)
            number,value = next(pins_in_file,(1,''))
            pin(key,name,value if next(pins_in_file,None) is None else '',number)
    for number,line in enumerate(read('.tool-versions').splitlines(),1):
        match = re.match(r'\s*([\w-]+)\s+([^#]+)',line)
        if match:
            pin(match[1],'.tool-versions',match[2],number)
    for name in ('mise.toml','.mise.toml','mise.local.toml','.mise.local.toml'):
        tools = False
        for number,line in enumerate(read(name).splitlines(),1):
            if line.strip().startswith('['):
                tools = line.partition('#')[0].strip()=='[tools]'
            match = re.match(r'''\s*([\w-]+)\s*=\s*["']([^"']+)["']''',line)
            if tools and match:
                pin(match[1],name,match[2],number)
            elif tools and '=' in line and not line.lstrip().startswith('#'):
                add('버전 선언',name,f'분석 일부 · {number}행 동적 도구 설정')
    declarations = dict(inherited,**pins)
    used = set()

    def tool(key, source, label=None, exe=None, version='', required=True, route=10, extra=()):
        exe = exe or key
        used.add(key)
        specs = list(declarations.get(key,()))
        if key in pins:
            required = True
            source = source or pins[key][0][len(path('')):]
        for file,value in [(source,version),*extra]:
            if value=='':
                continue
            if len(specs)>=32:
                specs.append((path(file),1,''))
                add('버전 선언',file,'분석 일부 · 선언 한도 초과')
                break
            value = value.strip() if isinstance(value,str) else ''
            text = cache.get(file,'')
            needle = value.lstrip('>=') if value.startswith('>=') and value not in text else value
            offset = text.find(needle)
            specs.append((path(file),text.count('\n',0,max(0,offset))+1,value))
        current = active.get(key,'')
        if not isinstance(current,str) or not re.fullmatch(VERSION,current):
            current = ''
        available = current or found(exe)
        detail = '홈 '+current if current else ('실행 파일 확인' if available else '실행 파일 없음')
        state = 'ready' if available else 'missing'
        if not current and sys.platform == 'darwin' and exe in ('swift','clang','make') and shutil.which(exe) == '/usr/bin/'+exe:
            if available:
                detail = '선택된 Apple 개발 도구에서 실행 파일 확인'
                if exe == 'swift' and specs:
                    current = selected_swift()
                    if current:
                        detail = '선택된 Apple 개발 도구 · Swift ' + current
                        digest.update(b'swiftc:' + current.encode())
            else:
                state, detail = 'unknown', 'macOS 실행 경로만 확인 · 개발 도구 선택 확인 필요'
        elif not current and exe in ('java','javac','python3') and shutil.which(exe) == '/usr/bin/'+exe:
            state, detail = 'unknown', 'macOS 기본 경로 · 실제 설치 확인 필요'
        evidence = []
        requested = []
        for file,line,value in specs:
            value = '8' if key=='java' and value=='1.8' else value
            requested.append(value)
            safe = value if versions.ranges(value,key) is not None else ''
            evidence.append(dict(file=file,line=line,requested=safe))
        action = ''
        if evidence:
            requirement = ' / '.join(f"{e['file']}:{e['line']} {e['requested'] or '분석 일부'}" for e in evidence)
            detail = '요구 '+requirement+' · '+detail
            comparison = versions.compare(current,requested,key)
            if comparison=='conflict':
                state = 'different'
                action = '버전 충돌 · 선언 간 요구 범위를 먼저 조정한 뒤 재점검'
            elif available:
                state = comparison
                if comparison=='unknown':
                    action = '이 작업 폴더의 실제 버전과 선언 형식 확인'
        add(label or key,source,detail,state,required,route,evidence=evidence,action=action,current=current)

    def marker(label, name, route=0):
        add(label,name,'선언 파일 확인','ready',True,route)

    def match(pattern, text):
        result = re.search(pattern,text,re.M|re.I)
        return result[1] if result else ''

    if relative=='.':
        # Linked checkouts are bound separately, after validating both registration directions.
        head = read('.git/HEAD').strip()
        if re.fullmatch(r'ref: refs/heads/[\w./-]+',head) and '..' not in head:
            read('.git/'+head[5:])
        for name in ('.git','.git/packed-refs','.git/index'):
            if regular(folder,name):
                info = (folder/name).stat()
                digest.update(os.fsencode(name)+f':{info.st_ino}:{info.st_ctime_ns}'.encode())
    attributes = read('.gitattributes')
    if any(re.search(r'\sfilter=lfs(?:\s|$)',line) for line in attributes.splitlines()
           if not line.lstrip().startswith('#')):
        tool('git-lfs','.gitattributes','Git LFS',route=3)
    pom = read('pom.xml')
    gradle = first('build.gradle.kts','build.gradle')
    pom = re.sub(r'<!--.*?-->','',pom,flags=re.S)
    gradle_text = re.sub(r'/\*.*?\*/|//[^\n]*','',read(gradle),flags=re.S)
    java_text = pom+'\n'+gradle_text
    java_source = first('pom.xml',gradle,'settings.gradle','settings.gradle.kts','build.sbt') or nested('.java','.kt','.scala')
    java = bool(java_source or 'java' in pins)
    if java:
        stack.append('Java')
        src = java_source
        jdk = match(r'<java\.version>\s*([^<]+)',pom)
        bytecode = match(r'<maven\.compiler\.(?:release|source|target)>\s*([^<]+)',pom)
        gradle_version = match(r'''(?:JavaLanguageVersion\.of\(|jvmToolchain\()\s*([^)]+)''',gradle_text)
        target = match(r'''(?:source|target)Compatibility\s*=?\s*(?:JavaVersion.VERSION_)?["']?([\d._]+)''',gradle_text)
        extra = [(gradle,gradle_version)]
        for name,level in (('pom.xml',bytecode),(gradle,target.replace('_','.'))):
            if level and level!='${java.version}':
                extra.append((name,'>='+('8' if level=='1.8' else level)))
        tool('java',src,'JDK','javac',jdk,route=11,extra=extra)
        duplicates = sum(len(values)>1 for values in module.jars.values())
        if duplicates:
            add('JAR 버전 충돌',src,f'같은 라이브러리의 복수 버전 {duplicates}건','different',route=32,
                action='배포 대상의 클래스 경로와 BOM 대조')
        if re.search(r'com\.android\.',java_text):
            add('Android SDK',gradle or src,'SDK·NDK·에뮬레이터 대상 확인',route=16)
        if re.search(r'egovframe',java_text,re.I):
            servlet = re.findall(r'\b(javax|jakarta)\.servlet\b',java_text)
            add('Servlet · WAS',src,'javax·jakarta 충돌' if len(set(servlet))>1 else 'JDK·WAS·테스트 DB 프로필 확인',
                'different' if len(set(servlet))>1 else 'unknown',route=32)
        for source,wrapper,name,exe,build in ((first('pom.xml'),'mvnw','maven','mvn','package'),(gradle,'gradlew','gradle','gradle','build')):
            if not source:
                continue
            if wrapper in files:
                read(wrapper)
                exe = './'+wrapper
                ok = bool(cache[wrapper]) and found(exe)
                config = '.mvn/wrapper/maven-wrapper.properties' if wrapper=='mvnw' else 'gradle/wrapper/gradle-wrapper.properties'
                version = match(r'(?:apache-maven|gradle)-([\d.]+)-(?:bin|all)',read(config))
                detail = ('선언 '+version+' · ' if version else '')+('실행 가능' if ok else '파일·실행 권한 확인')
                add(name.title()+' Wrapper',wrapper,detail,'ready' if ok else 'configure',True,11)
                if not ok:
                    continue
            else:
                tool(name,source,name.title(),exe,route=11)
            command('빌드',source,exe,build)
            command('테스트',source,exe,'test')
        for pattern,label in ((r'egovframe','eGovFrame'),(r'spring-boot','Spring Boot'),(r'junit','JUnit'),(r'tomcat','Tomcat')):
            if re.search(pattern,java_text,re.I):
                stack.append(label)
                add(label, 'pom.xml' if re.search(pattern,pom,re.I) else gradle,'의존성 선언 · JAR 확인 필요','unknown',True,32)

    package = obj('package.json')
    node_deps = {}
    for key in ('dependencies','devDependencies','optionalDependencies'):
        if isinstance(package.get(key),dict):
            node_deps.update(package[key])
    optional = package.get('optionalDependencies')
    optional = optional if isinstance(optional,dict) else {}
    # A script bundled under Sources does not imply Node; TypeScript does.
    # Qt projects use .ts for XML translations.
    locks = {'pnpm-lock.yaml':'pnpm','yarn.lock':'yarn','bun.lock':'bun','bun.lockb':'bun','package-lock.json':'npm','npm-shrinkwrap.json':'npm'}
    node_source = first('package.json','pnpm-workspace.yaml','nx.json','turbo.json',*locks) or nested('.js','.jsx','.mjs','.cjs','.vue','.tsx','.ts')
    node_root = node_source and '/' not in node_source
    if node_source or 'node' in pins:
        stack.append('Node.js')
        engines = package.get('engines')
        source = node_source
        tool('node',source,'Node.js',version=engines.get('node','') if isinstance(engines,dict) else '',
             required=bool(node_root) or not declared_root,route=11)
        pm_value = package.get('packageManager','')
        pm = re.fullmatch(r'(npm|pnpm|yarn|bun)(?:@([0-9]+(?:\.[0-9]+){0,2})(?:\+[\w.-]+)?)?',pm_value) if isinstance(pm_value,str) else None
        ts = nested('.ts','.tsx')
        if ts and 'typescript' not in node_deps:
            tool('tsc',ts,'TypeScript',required=False,route=16)
        lock = first(*locks)
        parent_manager = modules.workspace_manager(folder,workspaces)
        manager = pm[1] if pm else locks.get(lock,parent_manager or ('pnpm' if 'pnpm-workspace.yaml' in files else 'npm'))
        if isinstance(package.get('name'),str):
            module.package = package['name']
            module.dependencies = set(node_deps)
        scripts = package.get('scripts')
        managers = {locks[n] for n in locks if n in files}
        ambiguous = (('packageManager' in package and not pm) or bool(managers-{manager}) or
                     parent_manager is not None and manager!=parent_manager)
        if 'workspaces' in package or 'pnpm-workspace.yaml' in files:
            patterns = modules.workspace_patterns(package,read('pnpm-workspace.yaml'))
            if patterns is None or not patterns and 'pnpm-workspace.yaml' in files:
                add('워크스페이스',source,'분석 일부 · 정적 패키지 경로와 관리자 확인',route=16)
                patterns = None
            workspaces.append((folder,patterns,False if ambiguous else manager))
        if ambiguous:
            evidence = [dict(file=path(n),line=1) for n in ('package.json',*locks) if n in files]
            add('패키지 관리자',source,'관리자 선언 또는 잠금 파일 충돌: '+', '.join(e['file'] for e in evidence),
                'configure',True,16,evidence=evidence,action='저장소가 지정한 관리자와 잠금 파일 확인')
        elif package or lock:
            tool(manager,'package.json' if pm else lock or source,version=pm[2] if pm else '',route=11 if manager=='pnpm' else 10)
        if isinstance(scripts,dict) and not ambiguous:
            if any(key in scripts for key in ('preinstall','install','postinstall','prepare')):
                add('설치 훅','package.json','패키지 설치 전 스크립트·네이티브 모듈 검토 필요',required=False,route=16)
            for action,label in (('build','빌드'),('test','테스트'),('test:unit','단위 테스트'),('test:ci','CI 테스트'),
                                 ('lint','정적 검사'),('typecheck','타입 검사'),('test:e2e','브라우저 테스트')):
                if isinstance(scripts.get(action),str) and scripts[action].strip():
                    command(label,'package.json',manager,'run',action)
        if node_deps:
            deps = node_deps.keys()-optional.keys()
            if deps:
                installed = directory(folder,'node_modules')
                if installed and len(deps)<=1000:
                    count = sum(bool(re.fullmatch(r'(?:@[\w-]+/)?[\w-][\w.-]*',dep)) and
                                regular(folder,'node_modules/'+dep+'/package.json') for dep in deps)
                    state = 'ready' if count==len(deps) else 'configure'
                    detail = f'직접 의존성 {count}/{len(deps)}개 설치 경로 확인'
                else:
                    detail = f'직접 의존성 {len(deps)}개 · 설치 경로 확인 필요'
                    state = 'unknown' if installed or '.pnp.cjs' in files else 'configure'
                add('Node 패키지',source,detail,state,True,16)
        for dep in ('react','vue','typescript','eslint','vite','webpack','next','nuxt','jest','vitest','@playwright/test','cypress'):
            if dep not in node_deps:
                continue
            if dep in ('react','vue'):
                stack.append(dep.title())
            present = regular(folder,'node_modules/'+dep+'/package.json')
            requested = node_deps[dep]
            detail = '로컬 패키지 확인' if present else '설치 경로 확인 필요'
            state = 'ready' if present else 'unknown' if '.pnp.cjs' in files else 'configure'
            if isinstance(requested,str) and versions.ranges(requested,'node') is not None:
                detail = '요구 '+requested+' · '+detail
                if present:
                    actual = obj('node_modules/'+dep+'/package.json').get('version')
                    if isinstance(actual,str) and re.fullmatch(VERSION,actual):
                        detail += ' '+actual
                        state = versions.compare(actual,[requested],'node')
                    else:
                        state = 'unknown'
            elif present:
                state = 'unknown'
            add(dep,source,detail,state,dep not in optional,16)

    py_root = first('pyproject.toml','requirements.txt','setup.py','Pipfile','uv.lock','poetry.lock','pytest.ini','tox.ini','environment.yml','environment.yaml') or (nested('.py') if '/' not in nested('.py') else '')
    py = py_root or nested('.py')
    python_declarations = {}
    for name in ('pyproject.toml','requirements.txt','Pipfile'):
        text = read(name)
        if not text:
            continue
        if '#' in text:
            # Preserve fragments in requirement URLs and quoted TOML values.
            if name == 'requirements.txt':
                text = re.sub(r'(?<!\S)#[^\n]*','',text)
            else:
                text = re.sub(r'''"(?:[^"\\\n]|\\.)*"|'[^'\n]*'|#[^\n]*''',
                              lambda m: '' if m[0].startswith('#') else m[0], text)
        python_declarations[name] = text
    python_text = '\n'.join(python_declarations.values())
    if py or 'python' in pins:
        stack.append('Python')
        version = match(r'''^\s*(?:requires-python|python)\s*=\s*["']([^"']+)''',read('pyproject.toml'))
        pip_version = match(r'''^\s*python_(?:full_)?version\s*=\s*["']([^"']+)''',read('Pipfile'))
        tool('python',py,'Python','python3',version,required=bool(py_root) or not declared_root,route=11,
             extra=[('Pipfile',pip_version)])
        venv = found('.venv/bin/python')
        add('가상환경',py or '.python-version','.venv 확인' if venv else '.venv 미감지','ready' if venv else 'configure',False,16)
        uv = first('uv.lock','uv.toml') or ('pyproject.toml' if '[tool.uv' in python_text else '')
        if uv:
            tool('uv',uv)
        if 'poetry.lock' in files:
            tool('poetry','poetry.lock')
        requirements = [line for line in read('requirements.txt').splitlines() if re.match(r'^[A-Za-z0-9_]',line.strip())]
        declared = match(r'^\s*dependencies\s*=\s*\[([^\]]*)\]',read('pyproject.toml'))
        if requirements or declared.strip():
            add('Python 패키지','requirements.txt' if requirements else 'pyproject.toml',
                '의존성 선언 · 가상환경에서 설치 버전 확인 필요','unknown',True,16)
        for name in ('pytest','ruff','mypy'):
            declared = first(name+'.ini',name+'.toml','.'+name+'.toml') or (py if re.search(r'\b'+name+r'\b',python_text,re.I) else '')
            local = '.venv/bin/'+name
            if declared:
                tool(name,declared,exe=local if found(local) else name,route=16)
        python = '.venv/bin/python' if venv else 'python3'
        if '[build-system]' in read('pyproject.toml'):
            command('빌드','pyproject.toml',python,'-m','build')
        # -B prevents writes only. Redirect reads too: timestamp .pyc files can
        # still match a same-size edit even after a fresh approval.
        test_python = (python,'-B','-X','pycache_prefix='+os.devnull)
        pytest = first('pytest.ini') or next((n for n,text in python_declarations.items() if 'pytest' in text),'')
        if pytest:
            command('테스트',pytest,*test_python,'-m','pytest')
        elif module.python_test:
            runner = str(Path(__file__).resolve().with_name('project_unittest.py'))
            source = py_root if py_root and read(py_root) else module.python_test
            # Discover only this module, but import it as a package. Never
            # search for package parents above the registered project.
            top = folder
            for _ in Path(relative).parts:
                if not regular(top,'__init__.py'):
                    break
                top = top.parent
            discovery = ('.',os.path.relpath(top,folder)) if top != folder else ()
            if module.python_tree:
                discovery = ('--test-tree',*discovery)
            # A test path is evidence of discovery, not a declaration. Decoding
            # the first file to empty text must not hide the rest of the suite.
            command('테스트',source,*test_python,runner,*discovery,require_text=False)

    swift_root = first('Package.swift','Package.resolved') or (nested('.swift') if '/' not in nested('.swift') else '')
    swift = swift_root or nested('.swift')
    if swift or xcode or 'swift' in pins:
        stack.append('Swift')
        version = match(r'swift-tools-version:\s*([\d.]+)',read('Package.swift'))
        tool('swift',swift or xcode,'Swift',version='>='+version if version else '',
             required=bool(swift_root or xcode) or not declared_root,route=16)
        root = developer_dir()
        sdk = _mac_sdk(root)
        if xcode and not _apple_tool(root,'xcodebuild'):
            state, detail = 'configure', 'Xcode 프로젝트 빌드에는 전체 Xcode 선택 필요'
        elif sdk:
            state, detail = 'ready', '선택된 개발 도구의 macOS SDK 확인'
        else:
            state, detail = 'unknown', '선택된 개발 도구에서 macOS SDK를 찾지 못함'
        add('Xcode · macOS SDK',xcode or swift or '.swift-version',detail,state,bool(xcode),16)
        if xcode:
            add('Xcode 대상',xcode,'scheme·배포 대상·시뮬레이터와 서명 필요 여부 확인',required=False,route=16)
            if xcode.endswith('.xcodeproj'):
                command('빌드',xcode+'/project.pbxproj','xcodebuild','build')
        if swift=='Package.swift':
            marker('Swift Package Manager',swift)
            command('빌드',swift,'swift','build')
            if '.testTarget' in read(swift) or directory(folder,'Tests'):
                command('테스트',swift,'swift','test')
    if first('go.mod','go.work','go.sum') or 'go' in pins or nested('.go'):
        stack.append('Go')
        source = first('go.mod','go.work','go.sum') or nested('.go')
        go_specs = []
        for name in ('go.mod','go.work'):
            for value in re.findall(r'^(?:go\s+|toolchain\s+go)([\d.]+)',read(name),re.M):
                go_specs.append((name,'>='+value))
        tool('go',source,'Go',extra=go_specs)
        if 'go.mod' in files:
            marker('Go 모듈','go.mod')
            command('빌드','go.mod','go','build','./...')
            command('테스트','go.mod','go','test','./...')
        lint = first('.golangci.yml','.golangci.yaml','.golangci.toml')
        tool('golangci-lint',lint or 'Go',required=bool(lint))
    rust = first('Cargo.toml','rust-toolchain.toml','rust-toolchain','Cargo.lock') or nested('.rs')
    if rust or 'rust' in pins:
        stack.append('Rust')
        minimum = match(r'''^\s*rust-version\s*=\s*["']([^"']+)''',read('Cargo.toml'))
        tool('rust',rust,'Rust','rustc',extra=[('rust-toolchain.toml',match(r'''channel\s*=\s*["']([^"']+)''',read('rust-toolchain.toml'))),
            ('rust-toolchain',read('rust-toolchain').strip()),('Cargo.toml','>='+minimum if minimum else '')])
        if 'build.rs' in files:
            add('Cargo build.rs','build.rs','빌드 시 프로젝트 코드 실행 · 실행 전 검토',required=False,route=16)
        if 'Cargo.toml' in files:
            tool('cargo','Cargo.toml','Cargo')
            command('빌드','Cargo.toml','cargo','build')
            command('테스트','Cargo.toml','cargo','test')
        for name,exe in (('clippy','cargo-clippy'),('rustfmt','rustfmt')):
            config = first(name+'.toml','.'+name+'.toml')
            tool(name,config or 'Rust',exe=exe,required=bool(config))
    net_nested = nested('.sln','.slnx') or nested('.csproj','.fsproj','.vbproj')
    if '/' not in net_nested:
        net_nested = ''
    net = suffix('.sln','.slnx','.csproj','.fsproj','.vbproj') or net_nested or first('global.json')
    if net or 'dotnet' in pins or nested('.cs','.fs','.vb'):
        stack.append('.NET')
        sdk = obj('global.json').get('sdk')
        tool('dotnet',first('global.json') or net or nested('.cs','.fs','.vb'),'.NET SDK',version=sdk.get('version','') if isinstance(sdk,dict) else '')
        if isinstance(sdk,dict) and 'rollForward' in sdk:
            add('.NET rollForward','global.json','SDK 대체 허용 범위와 대상 TFM·RID 확인',route=16)
        if net and net!='global.json':
            add('NuGet',net,'패키지 복원 상태 확인 필요',route=16)
            target = [net] if net==net_nested else []
            command('빌드',net,'dotnet','build',*target)
            command('테스트',net,'dotnet','test',*target)
    cmake = read('CMakeLists.txt')
    make = first('Makefile','makefile','GNUmakefile')
    cpp_types = ('.c','.cpp','.cc','.cxx','.h','.hpp')
    cpp = first('CMakeLists.txt','CMakePresets.json','meson.build','configure.ac','vcpkg.json','conanfile.py') or nested(*cpp_types)
    if cpp:
        stack.append('C/C++')
        tool('clang',cpp,'Clang',required='clang' in cmake.lower(),route=16)
        if cmake:
            minimum = match(r'cmake_minimum_required\(\s*VERSION\s+([0-9.]+)',cmake)
            tool('cmake',cpp,'CMake',version='>='+minimum if minimum else '')
            tool('ninja',cpp,'Ninja',required='Ninja' in cmake)
            configured = regular(folder,'build/CMakeCache.txt')
            add('CMake 빌드 폴더',cpp,'build 확인' if configured else 'build 폴더 구성 필요','ready' if configured else 'configure',True,16)
            command('빌드',cpp,'cmake','--build','build')
            if re.search(r'enable_testing|add_test|include\(CTest',cmake,re.I):
                command('테스트',cpp,'ctest','--test-dir','build')
    if make:
        tool('make',make,'Make',route=16)
        for target in ('build','all','ci','test','test-cli','check'):
            if re.search('^'+target+r'\s*:',read(make),re.M):
                command('빌드' if target in ('build','all') else '테스트',make,'make',target)
    for script,kind in (('build.sh','빌드'),('test.sh','테스트'),('test-views.sh','화면 테스트')):
        if script in files:
            command(kind,script,'./'+script)
    project_languages.inspect(stack,first,nested,read,obj,match,tool,add,command,pins,declared_root)
    for key in ('node','npm','pnpm','yarn','bun','maven','gradle','uv','terraform','ruby','php','deno','dart','flutter','zig','elixir','erlang','julia'):
        if key in pins and key not in used:
            tool(key,'',exe='mvn' if key=='maven' else key,route=11 if key in runtime.TOOLS else 10)

    compose = first(*ct.COMPOSE)
    container = first('Dockerfile',compose)
    if container:
        stack.append('Docker')
        tool('docker',container,'Docker',route=14)
        if compose:
            add('Compose',compose,'서비스 선언 · 플러그인·실행 상태 확인 필요',route=14)
    k8s = first(*ct.MANIFESTS,'kustomization.yaml')
    if k8s:
        stack.append('Kubernetes')
        tool('kubectl',k8s,'Kubernetes CLI',route=14)
    if 'Chart.yaml' in files:
        stack.append('Helm')
        tool('helm','Chart.yaml','Helm',route=14)
    if not (container or k8s or 'Chart.yaml' in files):
        add('컨테이너','루트 선언','컨테이너 선언 없음','na',False)

    keys = set(re.findall(r'^\s*(?:export\s+)?([A-Za-z_][A-Za-z_0-9]{0,127})\s*=',read('.env.example'),re.M))
    if keys:
        local = regular(folder,'.env')
        if len(keys)>256:
            add('환경변수','.env.example',f'키 {len(keys)}개 중 처음 256개만 점검','unknown')
        for key in sorted(keys)[:256]:
            exported = bool(os.environ.get(key))
            add(key,'.env.example','프로세스에 설정됨' if exported else '.env 존재 · 키 설정 여부 미확인' if local else '환경변수 설정 확인 필요',
                'ready' if exported else 'unknown' if local else 'configure',True,16)
    else:
        add('환경변수','.env.example','키 선언 없음','na',False)
    evidence = [('pom.xml',pom),(gradle,read(gradle)),('package.json',' '.join(node_deps)),(py,python_text),
                (compose,read(compose)),('Dockerfile',read('Dockerfile')),('.env.example',' '.join(keys))]
    db_found = False
    for label,pattern in (('PostgreSQL',r'postgres|psycopg|\bpg\b'),('MySQL',r'mysql'),('MariaDB',r'mariadb'),
                          ('Redis',r'redis'),('MongoDB',r'mongo(db|ose)'),('Oracle',r'ojdbc|oracle'),('SQLite',r'sqlite')):
        src = next((n for n,text in evidence if n and re.search(pattern,text,re.I)),None)
        if src:
            db_found = True
            add(label,src,'연동 단서 · 로컬·원격 DB 구성 확인 필요','unknown',False,13)
    if not db_found:
        dbkey = any(re.match(r'(DB_|DATABASE_)',k) for k in keys)
        add('데이터베이스','.env.example' if dbkey else '루트 선언','연결 설정 확인 필요' if dbkey else 'DB 선언 없음','unknown' if dbkey else 'na',False,13)
    llm = first('Modelfile') or suffix('.gguf') or next((n for n,text in evidence if n and re.search(r'ollama|llama[._-]cpp|mlx[-_]lm|\bgguf\b|vllm|LOCAL_LLM',text,re.I)),'')
    if llm:
        stack.append('로컬 LLM')
        add('추론 엔진 · API',llm,'실행 환경·GPU·API 확인 필요 · 요청하지 않음','unknown',True,40)
        model = bool(suffix('.gguf'))
        add('모델',llm,'GGUF 파일 확인' if model else '모델 경로 확인 필요','ready' if model else 'unknown',True,41)

    if 'AGENTS.md' in files:
        add('작업 지침','AGENTS.md','파일 확인 · 실행 권한 아님','ready',False,16)
    for label,candidates in (
        ('기여 절차',('CONTRIBUTING.md','CONTRIBUTING','.github/CONTRIBUTING.md','docs/CONTRIBUTING.md')),
        ('개발 문서',('DEVELOPMENT.md','docs/development.md','HACKING','HACKING.md')),
        ('행동 강령',('CODE_OF_CONDUCT.md','.github/CODE_OF_CONDUCT.md')),
        ('보안 신고',('SECURITY.md','.github/SECURITY.md')),('라이선스',('LICENSE','LICENSE.md','COPYING')),
        ('리뷰 담당',('CODEOWNERS','.github/CODEOWNERS','.gitlab/CODEOWNERS','docs/CODEOWNERS')),
        ('PR/MR 양식',('.github/PULL_REQUEST_TEMPLATE.md','.github/pull_request_template.md','.gitlab/merge_request_templates/Default.md')),
        ('설치 절차',('INSTALL','INSTALL.md')),('서브모듈',('.gitmodules',)),
        ('편집 규칙',('.editorconfig',)),('훅',('.pre-commit-config.yaml','.husky/pre-commit')),
        ('개발 컨테이너',('.devcontainer/devcontainer.json','.devcontainer.json')),('Spec Kit',('.specify/memory/constitution.md',))):
        source = next((n for n in candidates if n in files or '/' in n and regular(folder,n)),None)
        if source:
            add(label,source,'작업 폴더의 선언 · 기준 브랜치와 대조 필요',required=False,route=16)
            if label=='기여 절차':
                text = read(source)
                for rule,pattern in (('DCO',r'\bDCO\b|Signed-off-by:'),('CLA',r'\bCLA\b|Contributor License Agreement'),
                                     ('커밋 서명',r'signed commits?|sign your commits?|GPG'),('변경 기록',r'CHANGELOG')):
                    hit = re.search(pattern,text,re.I)
                    if hit:
                        line = text.count('\n',0,hit.start())+1
                        add(rule,source,f'{line}행 · 적용 조건과 이행 여부 확인',required=False,route=16,
                            evidence=[dict(file=path(source),line=line)])
    if relative=='.':
        for label,locations in (('이슈 양식',('.github/ISSUE_TEMPLATE','.gitlab/issue_templates')),
                                ('PR/MR 양식 폴더',('.github/PULL_REQUEST_TEMPLATE','.gitlab/merge_request_templates'))):
            for location in locations:
                if directory(folder,location):
                    add(label,location,'기준 브랜치에서 적용 양식과 필수 항목 확인',required=False,route=16)
        ci = [n for n in ('.gitlab-ci.yml','.gitlab-ci.yaml','Jenkinsfile','azure-pipelines.yml') if n in files]
        if directory(folder,'.github/workflows'):
            try:
                with os.scandir(folder/'.github/workflows') as entries:
                    for i,entry in enumerate(entries):
                        if i>=128:
                            add('CI 분석','.github/workflows','분석 일부 · 탐색 한도 초과',required=False)
                            break
                        if entry.name.isprintable() and entry.name.endswith(('.yml','.yaml')) and entry.is_file(follow_symlinks=False):
                            ci.append('.github/workflows/'+entry.name)
            except OSError:
                add('CI 분석','.github/workflows','분석 일부 · 읽기 권한 확인',required=False)
        for name in sorted(ci) or ['CI/CD']:
            add('CI/CD',name,'선언 확인 · 실행 결과 미확인' if ci else '로컬 선언 없음 · 원격 규칙 미확인',
                'unknown',False,16,action='제출 SHA의 필수 검사와 실행 결과 대조')
            if ci:
                text = read(name)
                for label,pattern in (('CI 매트릭스',r'^\s*matrix\s*:'),('외부 CI 선언',r'^\s*(?:include\s*:|uses:\s*\S+/.github/workflows/)')):
                    hit = re.search(pattern,text,re.M)
                    if hit:
                        line = text.count('\n',0,hit.start())+1
                        add(label,name,f'{line}행 · 분석 일부 · 판본과 적용 대상 확인',required=False,route=16,
                            evidence=[dict(file=name,line=line)])
    mcp = first('.mcp.json','mcp.json') or ('.vscode/mcp.json' if regular(folder,'.vscode/mcp.json') else '')
    if mcp:
        config = obj(mcp)
        servers = config.get('mcpServers',config.get('servers'))
        ok = isinstance(servers,dict) and bool(servers) and all(isinstance(v,dict) and (v.get('command') or v.get('url')) for v in servers.values())
        add('MCP',mcp,f'서버 선언 {len(servers)}개 · 연결 안 함' if ok else '서버 설정 확인 필요','ready' if ok else 'configure',False,26)
    else:
        add('MCP','.mcp.json','서버 선언 없음','na',False)
    if 'Brewfile' in files:
        tool('brew','Brewfile','Homebrew')
        packages = re.findall(r'''^\s*(brew|cask)\s+["']([a-zA-Z0-9+@._/-]{1,100})["']''',read('Brewfile'),re.M)
        if len(packages)>512:
            add('Homebrew 패키지','Brewfile','처음 512개만 점검','unknown')
        for kind,name in packages[:512]:
            leaf = name.split('/')[-1]
            if leaf in ('','.','..'):
                continue
            root = 'Cellar' if kind=='brew' else 'Caskroom'
            installed = any((Path(base)/root/leaf).is_dir() for base in ('/opt/homebrew','/usr/local'))
            add(name,'Brewfile',kind+' · '+('설치 경로 확인' if installed else '기본 설치 경로에 없음'),'ready' if installed else 'missing',True,10)
    return rows,commands,stack,declarations,java


def run(folder, ident, token):
    report = inspect(folder,{})
    command = next((c for c in report['commands'] if c['id']==ident and c['token']==token),None)
    w.require(command and command['available'],report['commandBlock'] or
              '소스·테스트·선언·명령 또는 설치 상태가 변경되었습니다. 다시 점검하고 승인하세요.')
    args = list(command['argv'])
    if '/' not in args[0]:
        args[0] = shutil.which(args[0])
        w.require(args[0] and os.path.isabs(args[0]),'실행 파일 경로 확인 필요')
    start = time.monotonic()
    # Build scripts can print environment variables, credentials, and private source.
    target = folder/command['module']
    w.require(target.resolve()==target and target.is_dir(),'모듈 경로를 다시 확인하세요.')
    with subprocess.Popen(args,cwd=target,start_new_session=True,stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL) as process:
        try:
            code = process.wait(timeout=300)
            status = '성공' if code==0 else '실패'
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid,signal.SIGKILL)
            except ProcessLookupError:
                pass
            code = process.wait()
            status = '시간 초과 · 5분 후 중단'
    return dict(status=status,code=code,seconds=round(time.monotonic()-start,2),command=command['command'])


def main(args):
    import studio
    execute = len(args)==5 and args[0]=='run' and args[3]=='--approve'
    w.require(len(args)==1 or execute,'프로젝트를 지정하세요. 실행하려면 명령별 승인이 필요합니다.')
    folder = Path(args[1] if execute else args[0])
    w.require(folder.is_absolute() and portfolio.project_group(folder) in studio.policy()['projects']
              and folder.is_dir() and folder.resolve()==folder and not folder.name.startswith('.')
              and not (folder/'.git').is_symlink() and not any(ord(c)<32 for c in str(folder)), '등록된 프로젝트 경로를 확인하세요.')
    return run(folder,args[2],args[4]) if execute else inspect(folder)


if __name__=='__main__':
    try:
        result = main(sys.argv[1:])
        print(json.dumps(result,ensure_ascii=False))
        if sys.argv[1]=='run' and result['status']!='성공':
            # The child code (including signals) stays in the JSON receipt.
            sys.exit(2)
    except (ValueError,OSError,RuntimeError) as exc:
        print(str(exc) if type(exc) is ValueError else '프로젝트 또는 실행 도구 접근 권한을 확인하세요.')
        sys.exit(1)
