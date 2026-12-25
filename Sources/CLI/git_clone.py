"""Clone only into a new checkout. Never print transport output or credentials."""
import ctypes
import json
import os
from pathlib import Path
import re
import shutil
import shlex
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

sys.path.insert(0,str(Path(__file__).resolve().parent))
import portfolio
import studio
from workbench import HOME, require

PATH = '/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin'
BAD_URL = '계정·토큰 없는 HTTPS 또는 git@호스트 SSH 저장소 주소를 입력하세요.'


def valid_path(value):
    return all(re.fullmatch(r'[\w][\w.+-]*|\.[\w][\w.+-]*', part) and
               part.lower() != '.git' for part in value.split('/'))


def remote(value):
    require(isinstance(value,str) and 0<len(value)<=2048 and not re.search(r'[\x00-\x20\x7f?#%\\]',value),BAD_URL)
    scp = re.fullmatch(r'git@([\w.-]+):(.+)',value)
    if scp:
        value = 'ssh://git@'+scp[1]+'/'+scp[2]
    try:
        url = urlsplit(value)
        host = url.hostname or ''
        port = url.port
    except ValueError:
        raise ValueError(BAD_URL) from None
    require(url.scheme in ('https','ssh') and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?',p)
            for p in host.split('.')) and port!=0,BAD_URL)
    authority = host+(':'+str(port) if port else '')
    require(url.netloc.lower()==('git@' if url.scheme=='ssh' else '')+authority,BAD_URL)
    path = url.path[1:].removesuffix('/').removesuffix('.git')
    require('/' in path and valid_path(path),BAD_URL)
    return url.scheme,authority,path


def existing(url: str) -> str:
    try:
        _,host,path = remote(url)
        for _,folder in portfolio.candidates(studio.policy()['projects']):
            config = folder/'.git/config'
            if not config.is_file() or config.is_symlink():
                continue
            try:
                proc = git('/','config','--no-includes','--file',str(config),'--get','remote.origin.url',check=False)
                if not proc.returncode and remote(proc.stdout.strip())[1:]==(host,path):
                    return str(folder)
            except (OSError,ValueError,subprocess.TimeoutExpired):
                continue
    except (OSError,ValueError):
        pass
    return ''


def git(cwd,*args,scheme='https',host='',helper='',check=True):
    # Do not let libcurl consult the user's .netrc for arbitrary manual hosts.
    env = dict(PATH=PATH,HOME='/var/empty',LC_ALL='C',GIT_CONFIG_NOSYSTEM='1',GIT_CONFIG_GLOBAL='/dev/null',
               GIT_ATTR_NOSYSTEM='1',GIT_TERMINAL_PROMPT='0',GIT_LFS_SKIP_SMUDGE='1',GIT_ALLOW_PROTOCOL=scheme,
               GH_PROMPT_DISABLED='1')
    if scheme=='ssh':
        from git_accounts import ssh_command
        env['GIT_SSH_COMMAND']=shlex.join(ssh_command(host))
    if 'SSH_AUTH_SOCK' in os.environ:
        env['SSH_AUTH_SOCK'] = os.environ['SSH_AUTH_SOCK']
    cmd = ['/usr/bin/git','-c','core.hooksPath=/dev/null','-c','core.fsmonitor=false',
           '-c','http.followRedirects=false','-c','core.protectHFS=true','-c','credential.helper=']
    if helper:
        cli = shutil.which(helper,path=PATH)
        require(cli,helper+' 설치와 로그인을 확인하세요.')
        env['MARU_CLONE_HOME'] = str(HOME)
        cmd.extend(['-c','credential.helper=!cd / && HOME=\"$MARU_CLONE_HOME\" '+cli+' auth git-credential'])
    proc = subprocess.run(cmd+list(args),cwd=cwd,env=env,stdin=subprocess.DEVNULL,stderr=subprocess.DEVNULL,
                          stdout=subprocess.PIPE,text=True,errors='replace',timeout=600)
    require(not check or not proc.returncode,'Git 작업 실패 · 주소, 브랜치, 계정 권한, SSH 에이전트와 호스트 키를 확인하세요.')
    return proc


def modules(folder,origin):
    file = folder/'.gitmodules'
    require(not file.is_symlink(),'서브모듈 설정 링크는 허용하지 않습니다.')
    if not file.exists():
        return []
    require(file.is_file() and file.stat().st_size<=262144,'서브모듈 설정 파일을 확인하세요.')
    rows = git(folder,'config','--no-includes','--file','.gitmodules','--null','--list').stdout
    entries = {}
    error = '같은 호스트·프로토콜의 안전한 서브모듈만 허용합니다.'
    for row in rows.split('\0')[:-1]:
        key,_,value = row.partition('\n')
        match = re.fullmatch(r'submodule\.(.+)\.(path|url|branch|ignore|shallow|fetchrecursesubmodules)',key)
        require(match and valid_path(match[1]),error)
        entry = entries.setdefault(match[1],{})
        require(match[2] not in entry,error)
        entry[match[2]] = value
    result = []
    for entry in entries.values():
        path = entry.get('path','')
        url = entry.get('url','')
        require(valid_path(path) and (folder/path).resolve()==folder/path and path not in result,error)
        if url.startswith('../'):
            parts = origin[2].split('/')
            while url.startswith('../') and parts:
                parts.pop()
                url = url[3:]
            require(parts and valid_path(url),error)
        else:
            require(remote(url)[:2]==origin[:2],error)
        result.append(path)
    return result


def uses_lfs(folder):
    p = git(folder,'grep','--cached','-q','-E','filter=lfs([[:space:]]|$)','--','.gitattributes','*/.gitattributes',check=False)
    require(p.returncode in (0,1),'LFS 속성 확인 실패')
    return p.returncode==0


def plan(data):
    url = data['url']
    scheme,host,path = remote(url)
    group = portfolio.cached_category(host,path) or data['group']
    require(group in portfolio.GROUPS and group in studio.policy()['projects'],'사용할 프로젝트 그룹을 확인하세요.')
    name = data['name'] or path.split('/')[-1]
    require(re.fullmatch(r'[\w][\w .+-]{0,179}',name) and not name.endswith((' ','.')),'폴더 이름을 확인하세요.')
    branch = data['branch']
    if 'kind' in data or 'sha' in data:
        require(data.get('kind') in ('branch','tag') and branch and
                re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}',data.get('sha','')),
                '원격 목록을 새로고침하고 브랜치나 태그를 다시 선택하세요.')
    if branch:
        require(len(branch)<=255 and not branch.startswith('-') and not re.search(r'[\s\x00-\x1f\x7f]',branch) and
                not git('/','check-ref-format','refs/heads/'+branch,check=False).returncode,'브랜치 또는 태그 이름을 확인하세요.')
    root = portfolio.project_root()
    base = Path(data['custom']) if data['custom'] else root/group
    require(base.is_absolute() and base.resolve()==base and base not in (HOME,Path('/')) and
            all(part.casefold()!='.git' for part in base.parts) and
            not any(ord(c)<32 for c in str(base)) and (not data['custom'] or base.is_dir()),'링크가 아닌 전용 폴더를 선택하세요.')
    require(base.parent!=root or base.name not in portfolio.GROUPS or base.name==group,'저장 위치와 프로젝트 그룹을 일치시키세요.')
    dest = base/name
    require(not os.path.lexists(dest),'같은 이름의 항목이 있습니다. 다른 폴더 이름을 선택하세요.')
    helper = data['helper'] if scheme=='https' else ''
    require(helper in ('','gh','glab'),'인증 방식을 확인하세요.')
    if helper:
        from git_accounts import hosts
        require(host=='github.com' if helper=='gh' else host!='github.com' and host in hosts(),
                '해당 호스트의 계정을 먼저 연결하세요.')
    require(all(type(data[k]) is bool for k in ('shallow','modules')),'복제 옵션을 확인하세요.')
    return dict(path=str(dest),host=host,group=group,auth='SSH' if scheme=='ssh' else
                (helper if helper and shutil.which(helper,path=PATH) else 'HTTPS'),
                lfs=bool(shutil.which('git-lfs',path=PATH)))


def publish(source,dest):
    # rename(2) alone would replace an empty directory created during the download.
    rename = ctypes.CDLL(None,use_errno=True).renamex_np
    require(rename(os.fsencode(source),os.fsencode(dest),4)==0,'대상 폴더가 변경됐거나 이동할 수 없습니다. 기존 항목은 유지됩니다.')


def _checkout_reviewed(folder,data,options):
    # --branch prefers a branch over a same-named tag. Fetch the qualified
    # ref instead, and verify its peeled commit before writing any files.
    name,sha = data['branch'],data['sha']
    branch = data['kind']=='branch'
    source = ('refs/heads/' if branch else 'refs/tags/')+name
    target = 'refs/remotes/origin/'+name if branch else source
    git(folder.parent,'init','--template=','--object-format='+('sha1' if len(sha)==40 else 'sha256'),str(folder))
    git(folder,'remote','add','origin',data['url'])
    args = ['fetch','--no-recurse-submodules']
    if data['shallow']:
        args.extend(['--depth','1'])
    specs = [source+':'+target]
    if not data['shallow']:
        specs.append('+refs/heads/*:refs/remotes/origin/*')
    fetched = git(folder,*args,'origin',*specs,check=False,**options)
    require(not fetched.returncode,'선택한 브랜치나 태그를 가져올 수 없습니다. 원격 목록을 새로고침하고 연결과 계정 권한을 확인하세요.')
    commit = git(folder,'rev-parse','--verify',target+'^{commit}',check=False)
    require(not commit.returncode and commit.stdout.strip()==sha,
            '선택한 브랜치나 태그의 커밋이 변경되었습니다. 원격 목록을 새로고침하고 다시 확인하세요.')
    if branch:
        git(folder,'checkout','-b',name,sha,'--')
        git(folder,'config','branch.'+name+'.remote','origin')
        git(folder,'config','branch.'+name+'.merge',source)
    else:
        git(folder,'checkout','--detach',sha,'--')
    require(git(folder,'rev-parse','--verify','HEAD').stdout.strip()==sha,
            '복제한 커밋이 선택한 커밋과 다릅니다. 원격 목록을 새로고침하세요.')


def clone(data):
    info = plan(data)
    dest = Path(info['path'])
    require(data['confirmed']==str(dest) and info['group']==data['group'],'분류 또는 저장 위치가 변경되었습니다. 다시 확인하세요.')
    dest.parent.mkdir(parents=True,exist_ok=True)
    require(dest.parent.resolve()==dest.parent,'저장 폴더 링크는 허용하지 않습니다.')
    origin = remote(data['url'])
    options = dict(scheme=origin[0],host=origin[1],helper=info['auth'] if info['auth'] in ('gh','glab') else '')
    with tempfile.TemporaryDirectory(prefix='.maru-',dir=dest.parent) as tmp:
        folder = Path(tmp)/'repo'
        if 'kind' in data:
            _checkout_reviewed(folder,data,options)
        else:
            args = ['clone','--template=','--no-local','--no-recurse-submodules']
            if data['shallow']:
                args.extend(['--depth','1'])
            if data['branch']:
                args.extend(['--branch',data['branch']])
            git(tmp,*args,'--',data['url'],str(folder),**options)
        paths = modules(folder,origin) if data['modules'] else []
        if paths:
            git(folder,'submodule','update','--init','--checkout','--',*paths,**options)
        info['usesLFS'] = uses_lfs(folder) or any(uses_lfs(folder/path) for path in paths)
        if data['custom'] and dest.parent!=portfolio.project_root()/info['group']:
            portfolio.record_clone(dest,info['group'],folder)
        publish(folder,dest)
    return info


def main(args):
    if args==['options']:
        from git_accounts import hosts
        return dict(root=str(portfolio.project_root()),groups=studio.policy()['projects'],hosts=hosts(),
                    lfs=bool(shutil.which('git-lfs',path=PATH)))
    require(args in (['plan'],['clone']),'복제 작업을 선택하세요.')
    data = json.load(sys.stdin)
    return plan(data) if args==['plan'] else clone(data)


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except ValueError as exc:
        sys.exit(str(exc))
    except (KeyError,TypeError,OSError,RuntimeError,subprocess.TimeoutExpired):
        sys.exit('복제 설정과 폴더 권한, 네트워크 연결을 확인하세요.')
