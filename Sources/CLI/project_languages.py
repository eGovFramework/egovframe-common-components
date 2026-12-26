"""Additional project evidence and fixed local tool probes. No project strings become argv."""
import re


# Display label, tool, manifests, source suffixes, check to review independently of tool availability.
LANGUAGES = (
    ('Objective-C','clang',(),('.m','.mm'),'Xcode SDK·배포 대상과 서명 필요 여부'),
    ('Kotlin','kotlinc',(),('.kt','.kts'),'Gradle JVM 대상·테스트'),
    ('Scala','sbt',('build.sbt',),('.scala',),'Scala·JVM 대상과 sbt test'),
    ('Deno','deno',('deno.json','deno.jsonc','deno.lock'),(),'잠금 파일과 권한 범위'),
    ('임베디드','pio',('platformio.ini',),('.ino',),'보드·MCU와 교차 빌드 대상 · 실물 플래시 제외'),
    ('Zephyr','west',('west.yml','prj.conf'),(),'보드·SDK와 호스트 테스트 · 플래시 제외'),
    ('Shell','shellcheck',(),('.sh','.bash','.zsh'),'셸 호환성·shfmt'),
    ('PowerShell','pwsh',('PSScriptAnalyzerSettings.psd1',),('.ps1','.psm1'),'PSScriptAnalyzer 검사'),
    ('문서','markdownlint',(),('.md','.rst'),'링크·맞춤법·생성물 반영 규칙'),
    ('MkDocs','mkdocs',('mkdocs.yml','mkdocs.yaml'),(),'문서 빌드와 링크 검사'),
    ('SQL','sqlfluff',(),('.sql',),'DB 버전·확장 및 빈 테스트 DB의 마이그레이션·복구'),
    ('dbt','dbt',('dbt_project.yml',),(),'테스트 프로필·스키마 계약과 데이터 품질'),
    ('Jupyter','jupyter',(),('.ipynb',),'커널·격리 환경과 데이터 접근 범위'),
    ('Ansible','ansible',('ansible.cfg','playbook.yml','playbook.yaml'),(),'인벤토리·구문 검사 · 배포 제외'),
    ('Elixir','mix',('mix.exs','mix.lock'),('.ex','.exs'),'Erlang/OTP 호환성과 잠금 파일'),
    ('Erlang','erl',('rebar.config','rebar.lock'),('.erl',),'OTP·rebar3 버전'),
    ('Lua','luarocks',(),('.lua','.rockspec'),'Lua 버전·rockspec'),
    ('R','R',('renv.lock',),('.R','.r'),'R·renv 잠금 파일'),
    ('Julia','julia',('Project.toml','Manifest.toml'),('.jl',),'Julia 환경·Manifest.toml'),
    ('Zig','zig',('build.zig','build.zig.zon'),('.zig',),'대상 아키텍처·의존성 선언'),
    ('Bazel','bazel',('WORKSPACE','WORKSPACE.bazel','MODULE.bazel','BUILD.bazel','.bazelversion'),('.bzl',),'도구 버전·빌드 대상'),
    ('Nix','nix',('flake.nix','flake.lock'),('.nix',),'flake 잠금·실행 환경'),
)


def inspect(stack,first,nested,read,obj,match,tool,add,command,pins,declared_root):
    for label,key,markers,extensions,review in LANGUAGES:
        manifest = first(*markers)
        source = manifest or nested(*extensions)
        if not source:
            continue
        stack.append(label)
        optional = label in ('Shell','문서','SQL','Objective-C') or label in ('Kotlin','Scala') and 'Java' in stack
        tool(key,source,required=not optional and bool(manifest or not declared_root),route=16)
        add(label+' 검증',source,review+' 확인 필요',required=False,route=16)

    ruby = first('Gemfile','Gemfile.lock','.ruby-version') or nested('.gemspec','.rb')
    if ruby or 'ruby' in pins:
        stack.append('Ruby')
        gem = read('Gemfile')
        version = match(r'''^\s*ruby\s+['"]([^'"]+)''',gem)
        tool('ruby',ruby,'Ruby',version=version,extra=[('Gemfile.lock',match(r'^\s*ruby ([0-9.]+)',read('Gemfile.lock')))])
        if first('Gemfile','Gemfile.lock'):
            tool('bundle',ruby,'Bundler')
            for key in ('rspec','rubocop'):
                if re.search(r'''gem\s+['"]'''+key+r'''['"]''',gem):
                    add(key,ruby,'Bundler 환경의 검사 도구·플러그인 확인',route=16)

    php = first('composer.json','composer.lock','.php-version') or nested('.php')
    if php or 'php' in pins:
        stack.append('PHP')
        package = obj('composer.json')
        deps = package.get('require')
        deps = deps if isinstance(deps,dict) else {}
        tool('php',php,'PHP',version=deps.get('php',''))
        if first('composer.json','composer.lock'):
            tool('composer',php,'Composer')
            count = sum(name.startswith('ext-') for name in deps)
            if count:
                add('PHP extensions',php,f'필수 확장 {count}개 · 로컬 PHP 모듈 확인',route=16)
            add('Composer 플러그인',php,'설치 훅·PHPStan·PHPUnit 구성 확인',required=False,route=16)

    dart = first('pubspec.yaml','pubspec.lock','.fvmrc') or nested('.dart')
    if dart:
        stack.append('Dart')
        pub = read('pubspec.yaml')
        version = match(r'''^\s+sdk:\s*['"]?([~^><=0-9. ]+)''',pub)
        tool('dart',dart,'Dart',version=version)
        flutter = first('.fvmrc') or re.search(r'^\s+flutter:',pub,re.M)
        if flutter:
            stack.append('Flutter')
            tool('flutter',first('.fvmrc') or dart,'Flutter',version=obj('.fvmrc').get('flutter',''))
            add('Flutter SDK',dart,'엔진 채널·Android/iOS SDK 및 기기 필요 여부 확인',required=False,route=16)
        if dart=='pubspec.yaml':
            command('정적 검사',dart,'flutter' if flutter else 'dart','analyze')
            command('테스트',dart,'flutter' if flutter else 'dart','test')

    terraform = first('.terraform.lock.hcl','.terraform-version') or nested('.tf','.tfvars')
    if terraform or 'terraform' in pins:
        stack.append('Terraform/OpenTofu')
        source = nested('.tf') or terraform
        version = match(r'''required_version\s*=\s*"([^"]+)"''',read(source)) if source else ''
        tool('terraform',source,'Terraform',version=version,required=False)
        tool('tofu',source,'OpenTofu',required=False)
        add('인프라 검증',source or '.tool-versions','저장소가 지정한 도구·잠금과 정적 검증 확인 · 원격 상태 조회·배포 제외',route=14)

    for key,files in (('pod',('Podfile','Podfile.lock')),('meson',('meson.build',)),('autoconf',('configure.ac','configure.in')),
                      ('conan',('conanfile.py','conanfile.txt')),('vcpkg',('vcpkg.json',)),('pipenv',('Pipfile','Pipfile.lock')),
                      ('conda',('environment.yml','environment.yaml')),('tox',('tox.ini',)),('nox',('noxfile.py',)),
                      ('task',('Taskfile.yml','Taskfile.yaml')),('just',('justfile','Justfile')),('kustomize',('kustomization.yml','kustomization.yaml'))):
        source = first(*files)
        if source:
            tool(key,source,route=16)
