"""User-only, standalone installer. Also runs via ssh python3 -I -B - on a restored Mac."""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

HOME = Path.home()
ROOT = HOME/'.local/share/maru-tools'
BIN = ROOT/'bin'
VERSIONS = {'rtk':'1.4.0','context-mode':'2.2.23','qmd':'2.9.0','codegraph':'1.6.7','omp':'19.8.14','node':'24.24.0'}
NPM = {
    'context-mode': ('context-mode','gEYxWwYneMwzwPyooGuDniTEVZIvM8eBlGOtaANLxwUoEze0+CeKFvUruGGhfxTSTcjDSFTagoGx88Tx0tQ5tQ=='),
    'qmd': ('@tobilu/qmd','N17hfztXcM1/LlXpNgPKzyI3C+2+EoZO21YUTwR92YifF6guMK4Qfg/xzsSSWWLjLgZ1deRGvhv8sVxoakAqeQ=='),
    'codegraph': ('@colbymchenry/codegraph','A3k8VPDF8T5bpVHuLVzpWvBgl3Hh4avvWlFYo6jY7CAEZ7Qcx1fFVvN/aFkPAEIRpFlkr7fs0v3R6yHRx0bNgw==')}
SHA = {'node':'a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14',
       'rtk':'a8914701b8b7406924b48f2427e819c79fc6e0a56c7f4ef871301cf4fe1b56cc',
       'omp':'47c2af460568b8cab892eae098e7580044b381178ff5e7bf6176e1ae2679dc8d'}
LOCAL = ('rtk','context-mode','qmd')
ROLES = {'brain':('rtk',),'home':LOCAL+('codegraph','omp')}
ROLE_LABELS = {'brain':'원격 추론','home':'원격 서비스'}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args, timeout=30):
    # No project environment, user npm credentials or lifecycle hooks for installation.
    env = dict(HOME=str(HOME),PATH=f'{ROOT}/node/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin',
               LANG='en_US.UTF-8',CODEGRAPH_TELEMETRY='0',NPM_CONFIG_USERCONFIG='/dev/null',
               NPM_CONFIG_REGISTRY='https://registry.npmjs.org/',NODE_LLAMA_CPP_SKIP_DOWNLOAD='true')
    r = subprocess.run(args,cwd=HOME,env=env,stdin=subprocess.DEVNULL,capture_output=True,
                       text=True,errors='replace',timeout=timeout)
    check(r.returncode==0,f'{Path(args[0]).name} 실행 실패 ({r.returncode})')
    return r.stdout.strip()


def digest(file,algorithm='sha256'):
    h=hashlib.new(algorithm)
    with file.open('rb') as stream:
        for chunk in iter(lambda:stream.read(1024*1024),b''):
            h.update(chunk)
    return h


def download(tool,path):
    version=VERSIONS[tool]
    if tool in NPM:
        package,expected=NPM[tool]
        url=f'https://registry.npmjs.org/{package}/-/{package.split("/")[-1]}-{version}.tgz'
    elif tool=='rtk':
        url=f'https://github.com/rtk-ai/rtk/releases/download/v{version}/rtk-oss-aarch64-apple-darwin.tar.gz'
    elif tool=='omp':
        url=f'https://github.com/can1357/oh-my-pi/releases/download/v{version}/omp-darwin-arm64'
    else:
        url=f'https://nodejs.org/dist/v{version}/node-v{version}-darwin-arm64.tar.gz'
    run('/usr/bin/curl','-q','-fsSL','--proto','=https','--proto-redir','=https','--max-time','180','-o',path,url,timeout=185)
    valid=(digest(path,'sha512').digest()==base64.b64decode(expected) if tool in NPM else digest(path).hexdigest()==SHA[tool])
    check(valid,tool+' 다운로드 해시 불일치')


def version(path):
    out=run(path,'--version',timeout=12)
    match=re.search(r'\b(\d+\.\d+\.\d+)\b',out.lstrip('v'))
    check(match,'버전 확인 실패')
    return match[1]


def executable(tool):
    for directory in (BIN,HOME/'.local/bin',Path('/opt/homebrew/bin'),Path('/usr/local/bin'),HOME/'.local/share/mise/shims'):
        path=directory/tool
        if path.is_file() and os.access(path,os.X_OK):
            return path
    return None


def private_dir(path):
    check(path.resolve()==path,'연결된 설치 경로는 사용할 수 없습니다.')
    path.mkdir(mode=0o700,parents=True,exist_ok=True)
    check(path.stat().st_uid==os.getuid() and not path.stat().st_mode & 0o022,'설치 경로 소유자·권한 확인 필요')


def node():
    folder=ROOT/'node'
    if not folder.exists():
        with tempfile.TemporaryDirectory(dir=ROOT) as temp:
            source=Path(temp)/'node.tgz'
            download('node',source)
            stage=Path(temp)/'node'
            stage.mkdir()
            run('/usr/bin/tar','-xzf',source,'--strip-components=1','-C',stage)
            check(version(stage/'bin/node')==VERSIONS['node'],'Node 버전 확인 필요')
            stage.rename(folder)
    check(folder.resolve()==folder and version(folder/'bin/node')==VERSIONS['node'],'전용 Node 경로 또는 버전 확인 필요')


def _identity(path):
    link=path.lstat()
    info=path.stat()
    return (str(path),link.st_dev,link.st_ino,link.st_ctime_ns,
            str(path.readlink()) if path.is_symlink() else None,
            str(path.resolve()),info.st_dev,info.st_ino,info.st_ctime_ns,info.st_mtime_ns)


def _node_identity():
    folder=ROOT/'node'
    binary=folder/'bin/node'
    npm=folder/'bin/npm'
    check(binary.resolve()==binary and folder in npm.resolve().parents and
          npm.is_file() and os.access(npm,os.X_OK),'전용 Node 경로 확인 필요')
    return _identity(binary),_identity(npm)


def upgradeable(tool,version):
    dest=BIN/tool
    old=ROOT/(tool+'-'+version)
    if (tuple(map(int,version.split('.')))>=tuple(map(int,VERSIONS[tool].split('.'))) or
            not dest.is_symlink() or dest.readlink()!=Path('..')/old.name/tool or
            (old/tool).resolve()!=old/tool or not (old/tool).is_file() or
            os.path.lexists(ROOT/(tool+'-'+VERSIONS[tool]))):
        return False
    for path in (ROOT,BIN,old,old/tool):
        info=path.stat()
        if path.resolve()!=path or info.st_uid!=os.getuid() or info.st_mode & 0o022:
            return False
    return dest.lstat().st_uid==os.getuid() and (old/tool).stat().st_nlink==1


def _parallel_candidate(key,path,value):
    # A user command can be a standalone executable or a link into another
    # installer. Never modify that path. Only offer a new private command.
    if (key not in ('codegraph','omp') or path!=HOME/'.local/bin'/key or
            tuple(map(int,value.split('.')))>=tuple(map(int,VERSIONS[key].split('.'))) or
            os.path.lexists(BIN/key) or os.path.lexists(ROOT/(key+'-'+VERSIONS[key]))):
        return False
    return (path.lstat().st_uid==os.getuid() and path.stat().st_uid==os.getuid() and
            not path.stat().st_mode & 0o022 and path.resolve().is_relative_to(HOME))


def install(tool,*,missing_only=False,approved=None):
    check(platform.system()=='Darwin' and platform.machine()=='arm64','Apple Silicon Mac 전용입니다.')
    check(tool in ROLES['home'],'지원하지 않는 도구')
    private_dir(ROOT)
    private_dir(BIN)
    dest=BIN/tool
    slot=ROOT/(tool+'-'+VERSIONS[tool])
    previous=None
    parallel=approved is not None and approved[0][0]!=str(dest)
    if parallel:
        check(not os.path.lexists(dest) and _identity(HOME/'.local/bin'/tool)==approved[0],'사용자 설치 변경 감지')
    elif approved is not None or os.path.lexists(dest):
        if approved is not None:
            check(_identity(dest)==approved[0],'도구 경로 변경 감지')
        check(not missing_only,'도구 경로 변경 감지')
        check(dest.is_symlink() and dest.resolve().parent.parent==ROOT and dest.resolve().name==tool,tool+' 기존 설치 보호')
        current=version(dest)
        if current==VERSIONS[tool] and dest.readlink()==Path('..')/slot.name/tool:
            return dest
        check(upgradeable(tool,current),tool+' 기존 설치 보호')
        previous=dest.readlink()
    check(not os.path.lexists(slot),tool+' 기존 설치 폴더 확인 필요')
    if tool in NPM:
        if approved is None:
            node()
        else:
            check(_node_identity()==approved[1],'전용 Node 변경 감지')
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        source=Path(temp)/'package.tgz'
        download(tool,source)
        stage=Path(temp)/'install'
        stage.mkdir()
        binary=stage/tool
        if tool in NPM:
            if approved is not None:
                check(_node_identity()==approved[1],'전용 Node 변경 감지')
            run(ROOT/'node/bin/npm','install','--prefix',stage,'--ignore-scripts','--no-audit','--no-fund',
                '--no-save',source,timeout=300)
            binary.write_text('#!/bin/sh\nexport PATH="$HOME/.local/share/maru-tools/node/bin:$PATH"\n'
                              'export CODEGRAPH_TELEMETRY=0 NODE_LLAMA_CPP_SKIP_DOWNLOAD=true\n'
                              f'exec "$HOME/.local/share/maru-tools/{slot.name}/node_modules/.bin/{tool}" "$@"\n')
        elif tool=='rtk':
            run('/usr/bin/tar','-xzf',source,'-C',stage,'rtk','LICENSE')
        else:
            source.rename(binary)
        binary.chmod(0o700)
        check(not os.path.lexists(slot),tool+' 기존 설치 폴더 확인 필요')
        staged=stage.stat()
        stage.rename(slot)
        link=Path('..')/slot.name/tool
        switched=False
        try:
            check(version(slot/tool)==VERSIONS[tool],tool+' 버전 불일치')
            if previous is None:
                if parallel:
                    check(_identity(HOME/'.local/bin'/tool)==approved[0] and
                          (tool not in NPM or _node_identity()==approved[1]),'사용자 설치 변경 감지')
                dest.symlink_to(link)
            else:
                pending=Path(temp)/'new-link'
                pending.symlink_to(link)
                if approved is not None:
                    check(_identity(dest)==approved[0] and
                          (tool not in NPM or _node_identity()==approved[1]),'설치 경로 변경 감지')
                check(dest.readlink()==previous,'도구 경로 변경 감지')
                pending.replace(dest)
                switched=True
                check(version(dest)==VERSIONS[tool] and dest.readlink()==link,tool+' 연결 버전 불일치')
        except (OSError,ValueError,subprocess.TimeoutExpired):
            if switched and dest.is_symlink() and dest.readlink()==link:
                pending.symlink_to(previous)
                pending.replace(dest)
            if slot.is_dir() and os.path.samestat(staged,slot.lstat()):
                shutil.rmtree(slot)
            raise
    return dest


def health(role):
    host='127.0.0.1'
    if role=='home':
        tailscale=executable('tailscale') or Path('/Applications/Tailscale.app/Contents/MacOS/Tailscale')
        peers=json.loads(run(tailscale,'status','--json'))['Peer'].values()
        candidates=[v for v in peers if v.get('Online') and re.fullmatch('(?:maru-)?brain(?:-server)?',v['HostName'],re.I)]
        check(len(candidates)==1,'Tailscale의 온라인 원격 추론 이름과 중복 여부를 확인하세요.')
        import ipaddress
        host=str(ipaddress.IPv4Address(candidates[0]['TailscaleIPs'][0]))
        check(ipaddress.IPv4Address(host) in ipaddress.ip_network('100.64.0.0/10'),'원격 추론 서버 주소 확인 필요')
    result=run('/usr/bin/curl','-q','--noproxy','*','--max-time','5','--max-filesize','8192','-fsS',f'http://{host}:8080/health')
    check(json.loads(result).get('status')=='ok','원격 추론 서버 health 응답 확인 필요')
    return '원격 추론 서버 /health 정상' if role=='brain' else '원격 서비스 → 원격 추론 /health 정상'


def _profile_data(tools):
    return {'mcpServers':{'codegraph':dict(command=str(tools['codegraph']),args=['serve','--mcp','--no-telemetry']),
                          'context-mode':dict(command=str(tools['context-mode']),args=['server','--agent','omp'])}}


def _legacy_profile(current,tools):
    # A previous WorkBench profile may still point at the preserved user
    # command. Offer a separate profile review; never edit it on tool update.
    expected=_profile_data(tools)
    servers=expected['mcpServers']
    if tools['codegraph']==BIN/'codegraph' and (HOME/'.local/bin/codegraph').is_file():
        servers['codegraph']['command']=str(HOME/'.local/bin/codegraph')
        if current==expected:
            return True
        servers['context-mode']['args']=[]
        if current==expected:
            return True
    expected=_profile_data(tools)
    expected['mcpServers']['context-mode']['args']=[]
    return current==expected


def home_profile(tools):
    # An opt-in profile: no changes to running agents, logins or the default profile.
    folder=HOME/'.omp/profiles/maru-home/agent'
    private_dir(folder)
    path=folder/'mcp.json'
    data=_profile_data(tools)
    if path.exists():
        check(not path.is_symlink() and path.stat().st_nlink==1,'프로필 경로 확인 필요')
        current=json.loads(path.read_text())
        if current==data:
            return
        check(_legacy_profile(current,tools),'기존 원격 서비스 프로필을 보존했습니다. 직접 확인하세요.')
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            stage=Path(tmp)/'mcp.json'
            stage.write_text(json.dumps(data,indent=2))
            stage.chmod(0o600)
            check(json.loads(path.read_text())==current,'프로필 변경 감지')
            stage.replace(path)
    else:
        with path.open('x') as f:
            json.dump(data,f,indent=2)


def _services(role):
    lines=[]
    if role=='brain':
        for label in ('local.qwen4-korean','local.brain-live.server','local.brain-auto.server'):
            result=subprocess.run(['/bin/launchctl','list',label],capture_output=True,text=True,timeout=5)
            name={'local.qwen4-korean':'원격 LLM','local.brain-live.server':'실시간 모니터링','local.brain-auto.server':'자동 제어'}[label]
            lines.append(name+(' 실행 중' if '\"PID\"' in result.stdout else ' 확인 필요'))
    labels={'home':['local.hermes-gateway','local.knowledge-search','local.appm.brain-relay'],
            'brain':['local.appm.brain-ops']}[role]
    for label in labels:
        result=subprocess.run(['/bin/launchctl','print','system/'+label],capture_output=True,text=True,timeout=5)
        name={'local.appm.brain-relay':'원격 추론 중계','local.appm.brain-ops':'원격 추론 관리'}.get(label,label)
        lines.append(name+(' 실행 중' if re.search(r'(?m)^\s*state = running$',result.stdout) else ' 확인 필요'))
    try:
        lines.append(health(role))
    except (OSError,ValueError,KeyError,subprocess.TimeoutExpired) as e:
        lines.append('원격 추론 서버 연결 미확인 · '+(str(e) if type(e)==ValueError else '네트워크 및 서비스 확인 필요'))
    return lines


def tool_versions(names):
    versions={}
    for key in names:
        try:
            path=executable(key)
            versions[key]=version(path) if path else None
        except (OSError,ValueError,subprocess.TimeoutExpired):
            versions[key]='unknown'
    return versions


def _profile_state(paths):
    path=HOME/'.omp/profiles/maru-home/agent/mcp.json'
    if path.resolve()!=path:
        return 'protected'
    if not path.exists():
        return 'missing'
    if not path.is_file() or path.stat().st_nlink!=1:
        return 'protected'
    try:
        current=json.loads(path.read_text())
    except (OSError,ValueError):
        return 'protected'
    data=_profile_data(paths)
    if current==data:
        return 'ready'
    return 'legacy' if _legacy_profile(current,paths) else 'protected'


def _snapshot(role,approved=None):
    versions=tool_versions(ROLES[role])
    paths={key:executable(key) or BIN/key for key in versions}
    profile=_profile_state(paths) if role=='home' else None
    updates={key:VERSIONS[key] for key,value in versions.items()
             if value not in (None,'unknown') and paths[key]==BIN/key and upgradeable(key,value)}
    parallel=[key for key,value in versions.items() if value not in (None,'unknown') and
              _parallel_candidate(key,paths[key],value)]
    updates.update((key,VERSIONS[key]) for key in parallel)
    node_state=node_id=None
    if any(key in NPM and (value is None or key in updates) for key,value in versions.items()):
        folder=ROOT/'node'
        if not os.path.lexists(folder):
            node_state='missing'
        else:
            try:
                node_id=_node_identity()
                node_state='ready' if version(folder/'bin/node')==VERSIONS['node'] else 'protected'
            except (OSError,ValueError,subprocess.TimeoutExpired):
                node_state='protected'
        if node_state!='ready':
            updates={key:value for key,value in updates.items() if key not in NPM}
    # Bind approval to the actual account, machine, tool paths and profile,
    # not to volatile service health. Never return paths or machine identifiers.
    home=HOME.stat()
    identity=[role,platform.node(),home.st_dev,home.st_ino,os.getuid(),versions,profile,node_state,
              node_id,VERSIONS,updates]
    for key,path in paths.items():
        if versions[key] is None:
            check(not os.path.lexists(path) and not os.path.lexists(ROOT/(key+'-'+VERSIONS[key])),
                  key+' 기존 설치 경로 확인 필요')
        else:
            path_id=_identity(path)
            identity.append(path_id)
            if approved is not None and key in updates:
                approved[key]=(path_id,node_id if key in NPM else None)
    revision=hashlib.sha256(json.dumps(identity,sort_keys=True).encode()).hexdigest()
    return dict(versions=versions,updates=updates,parallel=[k for k in parallel if k in updates],
                profile=profile,node=node_state,revision=revision)


def _restore(role,state):
    check('unknown' not in state['versions'].values() and 'protected' not in (state['profile'],state['node']),
          '기존 프로필과 도구 버전을 먼저 확인하세요.')
    paths={}
    for key,current in state['versions'].items():
        path=executable(key)
        check((path is None)==(current is None),'도구 경로 변경 감지')
        paths[key]=path or install(key,missing_only=True)
    if role=='home' and state['profile'] in ('missing','legacy'):
        check(_profile_state(paths)==state['profile'],'프로필 변경 감지')
        home_profile(paths)


def server(role,apply,revision=None,*,update=False):
    check(not update or (apply and revision is not None),'업데이트 승인 정보 확인 필요')
    check(role in ROLES and os.getuid()!=0,'서버 사용자 계정으로 실행하세요.')
    expected={'home':'agents','brain':'cortex'}[role]
    check(run('/usr/bin/id','-un')==expected,ROLE_LABELS[role]+' 계정 불일치')
    # A disconnected installer can still be running when the next check arrives.
    fd=os.open(HOME,os.O_RDONLY)
    try:
        fcntl.flock(fd,(fcntl.LOCK_EX if apply else fcntl.LOCK_SH)|fcntl.LOCK_NB)
        approved={} if update else None
        result=_snapshot(role,approved)
        outcome='checked'
        if apply:
            if revision is not None and revision!=result['revision']:
                outcome='stale'
            elif update:
                targets=result['updates']
                completed=set()
                for key in targets:
                    try:
                        install(key,approved=approved[key])
                        completed.add(key)
                    except (OSError,ValueError,subprocess.TimeoutExpired):
                        continue
                result=_snapshot(role)
                verified=sum(result['versions'][key]==targets[key] for key in completed)
                outcome='failed' if not verified else 'partial' if verified<len(targets) else 'updated'
            else:
                try:
                    _restore(role,result)
                    outcome='restored'
                except (OSError,ValueError,subprocess.TimeoutExpired):
                    if revision is None:
                        raise
                    outcome='failed'
                previous=result
                result=_snapshot(role)
                if outcome=='failed' and any(v is None and result['versions'][k] not in (None,'unknown')
                                              for k,v in previous['versions'].items()):
                    outcome='partial'
        services=_services(role)
        result.update(services=[line.endswith((' 실행 중',' 정상')) for line in services],outcome=outcome)
        result['details']=services
        return result
    finally:
        os.close(fd)


if __name__=='__main__':
    os.umask(0o077)
    try:
        check((len(sys.argv)==3 and sys.argv[2] in ('check','setup','inspect')) or
              (len(sys.argv)==4 and sys.argv[2] in ('restore','update') and re.fullmatch('[0-9a-f]{64}',sys.argv[3])),
              '역할과 작업을 확인하세요.')
        verb=sys.argv[2]
        result=server(sys.argv[1],verb in ('setup','restore','update'),
                      sys.argv[3] if len(sys.argv)==4 else None,update=verb=='update')
        if verb in ('inspect','restore','update'):
            del result['details']
            print(json.dumps(result))
        else:
            for name,value in result['versions'].items():
                print(name,value or '미설치')
            if result['profile']:
                print('OMP 원격 서비스 프로필',result['profile'])
            print(*result['details'],sep='\n')
    except (OSError,ValueError,subprocess.TimeoutExpired) as error:
        sys.exit(str(error) if type(error)==ValueError else '경로·권한·네트워크 또는 제한 시간 확인 필요')
