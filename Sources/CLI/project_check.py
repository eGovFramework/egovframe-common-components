"""Read project declarations locally; execute only a freshly approved fixed command."""
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import container_tools as ct
import portfolio
import runtime
import workbench as w


VERSION = r'(?:temurin-|zulu-|v)?\d{1,5}(?:\.\d{1,5}){0,3}(?:\+[0-9.]+)?'
CONSTRAINT = r'(?:[~^<>=]{0,2}\s*' + VERSION + r'(?:\.x)?)(?:[, ]+\s*[<>=]{1,2}\s*' + VERSION + r')*'


def compatible(actual, requested):
    """Only compare numeric pins and simple ranges. Unknown syntax isn't a mismatch."""
    if not re.fullmatch(VERSION, actual) or not re.fullmatch(CONSTRAINT, requested):
        return None
    def parts(value):
        return tuple(map(int, re.findall(r'\d+', value.split('+')[0])))
    current = parts(actual)
    for op, version in re.findall(r'([~^<>=]{0,2})\s*(' + VERSION + r')', requested):
        target = parts(version)
        left, right = current + (0,)*(4-len(current)), target + (0,)*(4-len(target))
        if op in ('~', '^'):
            width = min(len(target), 2) if op == '~' else next((i+1 for i,v in enumerate(target) if v),len(target))
            matches = left >= right and left[:width] == right[:width]
        elif op in ('', '=', '=='):
            matches = left[:len(target)] == target
        elif op in ('>', '>=', '<', '<='):
            matches = {'>':left>right, '>=':left>=right, '<':left<right, '<=':left<=right}[op]
        else:
            return None
        if not matches:
            return False
    return True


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
    files, xcode = set(), ''
    with os.scandir(folder) as entries:
        for entry in entries:
            if entry.is_file(follow_symlinks=False):
                files.add(entry.name)
            elif entry.name.endswith('.xcodeproj') and entry.is_dir(follow_symlinks=False):
                xcode = entry.name if not xcode else min(xcode,entry.name)
    names = sorted(files)
    digest = hashlib.sha256(os.fsencode(folder))
    info = folder.stat()
    digest.update(f'{info.st_dev}:{info.st_ino}'.encode())
    cache = {}

    def add(label, source, detail, state='unknown', required=True, route=0):
        rows.append(dict(label=label, source=source, detail=detail, state=state, required=required, route=route))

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

    sources, unreadable = portfolio.source_files(folder)
    for name in unreadable:
        add('소스 폴더',name,'읽을 수 없어 소스 종류를 확인하지 못함 · 폴더 권한 확인 필요',required=False)

    def nested(*extensions):
        return min((sources[e] for e in extensions if e in sources), default='')

    # Without a root manifest, Sources is the only evidence of the toolchain.
    # With one, a helper script there does not make another toolchain mandatory.
    declared_root = bool(xcode or first('Package.swift','package.json','pom.xml','build.gradle','build.gradle.kts',
                                        'go.mod','Cargo.toml','CMakeLists.txt','pyproject.toml','requirements.txt')
                         or suffix('.sln','.slnx','.csproj','.fsproj','.vbproj','.pro'))

    @lru_cache(maxsize=1)
    def developer_dir():
        return _developer_dir()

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

    def command(kind, source, *args):
        if source not in cache:
            read(source)
        if not cache[source]:
            return
        available = found(args[0])
        if available:
            target = executable(args[0]).resolve()
            stat = target.stat()
            digest.update(os.fsencode(target)+f':{stat.st_ino}:{stat.st_mtime_ns}'.encode())
        commands.append(dict(id=str(len(commands)),kind=kind,source=source,argv=args,
                             command=' '.join(args),available=available))

    pins = {}
    for name, key in (('.nvmrc','node'),('.node-version','node'),('.java-version','java'),
                      ('.python-version','python'),('.go-version','go'),('.swift-version','swift')):
        if name in files:
            pins[key] = (name, read(name).strip())
    for key, value in re.findall(r'^([\w-]+)\s+([^\s#]+)',read('.tool-versions'),re.M):
        pins[{'nodejs':'node','golang':'go'}.get(key,key)] = ('.tool-versions',value)
    for name in ('mise.toml','.mise.toml','mise.local.toml','.mise.local.toml'):
        tools = False
        for line in read(name).splitlines():
            if line.strip().startswith('['):
                tools = line.strip().split('#')[0].strip() == '[tools]'
            match = re.match(r'''\s*([\w-]+)\s*=\s*["']([^"']+)["']''',line)
            if tools and match:
                pins[match[1]] = (name,match[2])

    def tool(key, source, label=None, exe=None, version='', required=True, route=10):
        exe = exe or key
        pin = pins.pop(key,None)
        if pin:
            source, version = pin
            required = True
        requested = version.strip() if isinstance(version,str) else ''
        if key == 'java' and requested == '1.8':
            requested = '8'
        current = active.get(key,'')
        if not re.fullmatch(VERSION,current):
            current = ''
        available = current or found(exe)
        detail = '홈 '+current if current else ('실행 파일 확인' if available else '실행 파일 없음')
        state = 'ready' if available else 'missing'
        if not current and sys.platform == 'darwin' and exe in ('swift','clang','make') and shutil.which(exe) == '/usr/bin/'+exe:
            if available:
                detail = '선택된 Apple 개발 도구에서 실행 파일 확인'
            else:
                state, detail = 'unknown', 'macOS 실행 경로만 확인 · 개발 도구 선택 확인 필요'
        elif not current and exe in ('java','javac','python3') and shutil.which(exe) == '/usr/bin/'+exe:
            state, detail = 'unknown', 'macOS 기본 경로 · 실제 설치 확인 필요'
        if requested:
            safe = len(requested)<=64 and re.fullmatch(CONSTRAINT,requested)
            detail = ('요구 '+requested if safe else '요구 버전 형식 확인 필요')+' · '+detail
            if available:
                match = compatible(current,requested) if safe else None
                state = 'unknown' if match is None else ('ready' if match else 'different')
        add(label or key,source,detail,state,required,route)

    def marker(label, name, route=0):
        add(label,name,'선언 파일 확인','ready',True,route)

    def match(pattern, text):
        result = re.search(pattern,text,re.M|re.I)
        return result[1] if result else ''

    attributes = read('.gitattributes')
    if any(re.search(r'\sfilter=lfs(?:\s|$)',line) for line in attributes.splitlines()
           if not line.lstrip().startswith('#')):
        tool('git-lfs','.gitattributes','Git LFS',route=3)
    pom = read('pom.xml')
    gradle = first('build.gradle.kts','build.gradle')
    java_text = pom+'\n'+read(gradle)
    java_source = first('pom.xml',gradle,'settings.gradle','settings.gradle.kts') or suffix('.java')
    java = bool(java_source or 'java' in pins or directory(folder,'src/main/java'))
    if java:
        stack.append('Java')
        src = java_source or 'src/main/java'
        version = match(r'<(?:java.version|maven.compiler.release|maven.compiler.source)>\s*([^<]+)',pom) or match(r'''(?:JavaLanguageVersion.of\(|sourceCompatibility\s*=?\s*(?:JavaVersion.VERSION_)?["']?)([\d.]+)''',java_text)
        tool('java',src,'JDK','javac',version,route=11)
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
    node_root = first('package.json') or suffix('.js','.ts','.tsx','.jsx','.vue')
    node_source = node_root or ('' if first('CMakeLists.txt') or suffix('.pro') else nested('.ts','.tsx'))
    if node_source or 'node' in pins:
        stack.append('Node.js')
        engines = package.get('engines')
        source = node_source
        tool('node',source,'Node.js',version=engines.get('node','') if isinstance(engines,dict) else '',
             required=bool(node_root) or not declared_root,route=11)
        pm = re.fullmatch(r'(npm|pnpm|yarn|bun)(?:@([\d.]+)(?:\+.*)?)?',str(package.get('packageManager','')))
        locks = {'pnpm-lock.yaml':'pnpm','yarn.lock':'yarn','bun.lock':'bun','bun.lockb':'bun','package-lock.json':'npm'}
        lock = first(*locks)
        manager = pm[1] if pm else locks.get(lock,'npm')
        if package or lock:
            tool(manager,'package.json' if pm else lock or source,version=pm[2] if pm else '',route=11 if manager=='pnpm' else 10)
        scripts = package.get('scripts')
        ambiguous = not pm and ('packageManager' in package or sum(n in files for n in locks)>1)
        if ambiguous:
            add('패키지 관리자','package.json','관리자 선언 또는 잠금 파일 충돌 확인 필요','configure',True,16)
        if isinstance(scripts,dict) and not ambiguous:
            for action,label in (('build','빌드'),('test','테스트'),('test:unit','단위 테스트'),('test:ci','CI 테스트')):
                if isinstance(scripts.get(action),str) and scripts[action].strip():
                    command(label,'package.json',manager,'run',action)
        if node_deps:
            deps = node_deps.keys()-optional.keys()
            if deps:
                installed = directory(folder,'node_modules')
                if installed and len(deps)<=1000:
                    count = sum(bool(re.fullmatch(r'(?:@[\w-]+/)?[\w-][\w.-]*',dep)) and
                                (folder/'node_modules'/dep/'package.json').is_file() for dep in deps)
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
            present = (folder/'node_modules'/dep/'package.json').is_file()
            requested = node_deps[dep]
            detail = '로컬 패키지 확인' if present else '설치 경로 확인 필요'
            state = 'ready' if present else 'unknown' if '.pnp.cjs' in files else 'configure'
            if isinstance(requested,str) and len(requested)<65 and re.fullmatch(CONSTRAINT,requested):
                detail = '요구 '+requested+' · '+detail
                if present:
                    path = 'node_modules/'+dep+'/package.json'
                    actual = obj(path).get('version') if regular(folder,path) else None
                    if isinstance(actual,str) and re.fullmatch(VERSION,actual):
                        detail += ' '+actual
                        state = 'ready' if compatible(actual,requested) else 'different'
                    else:
                        state = 'unknown'
            add(dep,source,detail,state,dep not in optional,16)

    py_root = first('pyproject.toml','requirements.txt','setup.py','Pipfile','uv.lock','poetry.lock','pytest.ini') or suffix('.py')
    py = py_root or nested('.py')
    python_text = '\n'.join(read(n) for n in ('pyproject.toml','requirements.txt','Pipfile'))
    if py or 'python' in pins:
        stack.append('Python')
        version = match(r'''^\s*(?:requires-python|python)\s*=\s*["']([^"']+)''',python_text)
        tool('python',py,'Python','python3',version,required=bool(py_root) or not declared_root,route=11)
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
        for name in ('pytest','ruff'):
            declared = first(name+'.ini',name+'.toml','.'+name+'.toml') or (py if re.search(r'\b'+name+r'\b',python_text,re.I) else '')
            local = '.venv/bin/'+name
            if declared:
                tool(name,declared,exe=local if found(local) else name,route=16)
        python = '.venv/bin/python' if venv else 'python3'
        if '[build-system]' in read('pyproject.toml'):
            command('빌드','pyproject.toml',python,'-m','build')
        if first('pytest.ini') or 'pytest' in python_text:
            command('테스트',first('pytest.ini') or py,python,'-m','pytest')
        elif py_root and directory(folder,'tests') or suffix('_test.py') or any(n.startswith('test_') and n.endswith('.py') for n in files):
            command('테스트',py,python,'-m','unittest','discover',*(['-s','tests'] if directory(folder,'tests') else []))

    swift_root = first('Package.swift') or suffix('.swift')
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
            command('빌드',xcode+'/project.pbxproj','xcodebuild','build')
        if swift=='Package.swift':
            marker('Swift Package Manager',swift)
            command('빌드',swift,'swift','build')
            if '.testTarget' in read(swift) or directory(folder,'Tests'):
                command('테스트',swift,'swift','test')
    if 'go.mod' in files or 'go' in pins or suffix('.go'):
        stack.append('Go')
        version = match(r'^go\s+([\d.]+)',read('go.mod'))
        tool('go',first('go.mod') or suffix('.go'),'Go',version='>='+version if version else '')
        if 'go.mod' in files:
            marker('Go 모듈','go.mod')
            command('빌드','go.mod','go','build','./...')
            command('테스트','go.mod','go','test','./...')
        lint = first('.golangci.yml','.golangci.yaml','.golangci.toml')
        tool('golangci-lint',lint or 'Go',required=bool(lint))
    rust = first('Cargo.toml','rust-toolchain.toml','rust-toolchain') or suffix('.rs')
    if rust or 'rust' in pins:
        stack.append('Rust')
        tool('rust',rust,'Rust','rustc',match(r'''channel\s*=\s*["']([^"']+)''',read('rust-toolchain.toml')) or read('rust-toolchain').strip())
        if 'Cargo.toml' in files:
            tool('cargo','Cargo.toml','Cargo')
            command('빌드','Cargo.toml','cargo','build')
            command('테스트','Cargo.toml','cargo','test')
        for name,exe in (('clippy','cargo-clippy'),('rustfmt','rustfmt')):
            config = first(name+'.toml','.'+name+'.toml')
            tool(name,config or 'Rust',exe=exe,required=bool(config))
    net_nested = nested('.sln') or nested('.csproj','.fsproj')
    net = suffix('.sln','.slnx','.csproj','.fsproj','.vbproj') or net_nested or first('global.json')
    if net or 'dotnet' in pins:
        stack.append('.NET')
        sdk = obj('global.json').get('sdk')
        tool('dotnet',first('global.json') or net,'.NET SDK',version=sdk.get('version','') if isinstance(sdk,dict) else '')
        if net and net!='global.json':
            add('NuGet',net,'패키지 복원 상태 확인 필요',route=16)
            target = [net] if net==net_nested else []
            command('빌드',net,'dotnet','build',*target)
            command('테스트',net,'dotnet','test',*target)
    cmake = read('CMakeLists.txt')
    make = first('Makefile','makefile','GNUmakefile')
    cpp_types = ('.c','.cpp','.cc','.cxx','.h','.hpp')
    cpp = first('CMakeLists.txt') or suffix(*cpp_types) or nested(*cpp_types)
    if cpp:
        stack.append('C/C++')
        tool('clang',cpp,'Clang',required='clang' in cmake.lower(),route=16)
        if cmake:
            tool('cmake',cpp,'CMake')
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
    for key in ('node','npm','pnpm','yarn','bun','maven','gradle','uv','terraform','ruby','php','deno'):
        if key in pins:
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

    for label,name in (('작업 지침','AGENTS.md'),('CI/CD',first('.gitlab-ci.yml','Jenkinsfile','azure-pipelines.yml'))):
        present = name in files
        if label=='CI/CD' and not present and directory(folder,'.github/workflows'):
            name = '.github/workflows'
            present = any(p.suffix in ('.yml','.yaml') and not p.is_symlink() and p.is_file() for p in (folder/name).iterdir())
        detail = '선언 파일 확인 · 실행 결과는 별도 확인' if label=='CI/CD' else '파일 확인'
        add(label,name or 'CI/CD',detail if present else '선언 없음','ready' if present else 'configure',False,16)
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
        declarations = re.findall(r'''^\s*(brew|cask)\s+["']([a-zA-Z0-9+@._/-]{1,100})["']''',read('Brewfile'),re.M)
        if len(declarations)>512:
            add('Homebrew 패키지','Brewfile','처음 512개만 점검','unknown')
        for kind,name in declarations[:512]:
            leaf = name.split('/')[-1]
            if leaf in ('','.','..'):
                continue
            root = 'Cellar' if kind=='brew' else 'Caskroom'
            installed = any((Path(base)/root/leaf).is_dir() for base in ('/opt/homebrew','/usr/local'))
            add(name,'Brewfile',kind+' · '+('설치 경로 확인' if installed else '기본 설치 경로에 없음'),'ready' if installed else 'missing',True,10)
    for entry in commands:
        entry['token'] = hashlib.sha256(digest.digest()+json.dumps(entry).encode()).hexdigest()
    required = [row for row in rows if row['required']]
    return dict(rows=rows,java=java,stack=stack,commands=commands,required=len(required),ready=sum(row['state']=='ready' for row in required))


def run(folder, ident, token):
    report = inspect(folder,{})
    command = next((c for c in report['commands'] if c['id']==ident and c['token']==token),None)
    w.require(command and command['available'],'선언·명령 또는 설치 상태가 변경되었습니다. 다시 점검하고 승인하세요.')
    args = list(command['argv'])
    if '/' not in args[0]:
        args[0] = shutil.which(args[0])
        w.require(args[0] and os.path.isabs(args[0]),'실행 파일 경로 확인 필요')
    start = time.monotonic()
    # Build scripts can print environment variables, credentials, and private source.
    with subprocess.Popen(args,cwd=folder,start_new_session=True,stdin=subprocess.DEVNULL,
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
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (ValueError,OSError,RuntimeError) as exc:
        print(str(exc) if type(exc) is ValueError else '프로젝트 또는 실행 도구 접근 권한을 확인하세요.')
        sys.exit(1)
