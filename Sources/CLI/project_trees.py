"""Project worktrees: local inspection and approval-bound actions."""
from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys

sys.path.insert(0,str(Path(__file__).resolve().parent))
import ax_agents as agents
import ops
import portfolio
import runtime
import studio
import workbench as w
from workbench import require


def git(folder,*args):
    p = portfolio.local_git(folder,*args)
    require(p.returncode==0,p.stderr[-500:] or "Git 상태를 확인하세요.")
    return p.stdout.rstrip("\n")


def checkout(root,row):
    path = Path(row['path'])
    require(not row['prunable'] and path.is_dir() and path.resolve()==path and
            not (path/'.git').is_symlink() and not any(ord(c)<32 for c in str(path)),
            '워크트리 경로 또는 연결 상태를 확인하세요.')
    common = Path(git(path,'rev-parse','--path-format=absolute','--git-common-dir'))
    require(common.samefile(root/'.git') and Path(git(path,'rev-parse','--show-toplevel')).samefile(path),
            '선택한 프로젝트와 연결되지 않은 경로입니다.')
    return path


def registration(root,path):
    # Git may reuse both a path and its worktrees/<id> after a prune. Bind the
    # registration to the actual directories, not their names or mutable HEAD.
    common = root/'.git'
    admin = Path(git(path,'rev-parse','--absolute-git-dir'))
    if path.samefile(root):
        require(admin.samefile(common),'기본 워크트리 관리 경로 확인 필요')
        name = 'main'
    else:
        require(not admin.is_symlink() and not (common/'worktrees').is_symlink() and
                admin.parent.samefile(common/'worktrees') and not (admin/'gitdir').is_symlink() and
                (admin/runtime.read(admin/'gitdir').rstrip('\n')).samefile(path/'.git'),
                '워크트리 관리 경로 확인 필요')
        name = 'worktrees/'+admin.name

    def stamp(folder):
        st = folder.stat()
        return [st.st_dev,st.st_ino,getattr(st,'st_birthtime',None)]
    return ops.digest([portfolio.path_key(common),stamp(common),name,stamp(admin),stamp(path)])


@contextmanager
def sprint_guard(path,key):
    # Keep the read transaction open through removal. A pre-link database
    # legitimately has no workspace_links table. Unreadable data is not empty.
    db = w.STATE.parent/'sprints/workspace.sqlite3'
    issue = '스프린트 연결을 확인할 수 없습니다. 저장소를 확인하세요.'
    require(not db.parent.is_symlink() and not db.is_symlink(),issue)
    try:
        db.stat()
    except FileNotFoundError:
        yield
        return
    try:
        with closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True,timeout=0.25)) as connection:
            connection.execute('BEGIN')
            if connection.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='workspace_links'").fetchone():
                for payload, in connection.execute("SELECT payload FROM workspace_links WHERE kind='tree'"):
                    link = json.loads(payload)
                    require(isinstance(link,dict) and link.get('kind')=='tree' and
                            isinstance(link.get('path'),str) and Path(link['path']).is_absolute() and
                            isinstance(link.get('key'),str) and link['key'],issue)
                    require(link['key']!=key and portfolio.path_key(link['path'])!=portfolio.path_key(path),
                            '스프린트 연결을 검토하고 해제한 뒤 삭제하세요.')
            yield
    except (sqlite3.Error,json.JSONDecodeError,UnicodeError,TypeError) as error:
        raise ValueError(issue) from error


def check_panes(path):
    import herdr_spaces
    for snapshot in herdr_spaces.live_snapshots():
        for group in ('panes','agents'):
            for item in snapshot[group]:
                known = False
                for field in ('cwd','foreground_cwd'):
                    cwd = item.get(field)
                    if not cwd or not Path(cwd).is_absolute():
                        continue
                    known = True
                    target = Path(cwd).resolve()
                    # Compare the ancestor at the tree's depth, including aliases
                    # due to case or Unicode normalization on the same volume.
                    if len(target.parts)>=len(path.parts):
                        ancestor = Path(*target.parts[:len(path.parts)])
                        require(not ancestor.exists() or not ancestor.samefile(path),
                                '사용 중인 Herdr 패널에서 작업 위치를 옮긴 뒤 삭제하세요.')
                require(known or group=='agents','Herdr 패널의 작업 위치를 확인할 수 없습니다.')


def changes(path,ignored=False):
    args = ['status','--porcelain=v1','-z','--untracked-files=all','--ignore-submodules=none']
    if ignored:
        args.append('--ignored=matching')
    records = iter(git(path,*args).split('\0'))
    files = []
    conflicts = count = 0
    for raw in records:
        if not raw:
            continue
        code,name = raw[:2],raw[3:]
        if 'R' in code or 'C' in code:
            name = next(records)+' → '+name
        conflict = 'U' in code or code in ('AA','DD')
        conflicts += int(conflict)
        count += 1
        if len(files)<200:
            files.append(('충돌 ' if conflict else '')+code+'  '+name)
        if ignored:
            break
    return files,conflicts,count


def task(root,path,row):
    if path.parent.parent==agents.ROOT:
        r = json.loads(runtime.read(path.parent/'task.json'))
        step = r['step']
        role = agents.ROLES[step] if step<len(agents.ROLES) else '검토자'
        state = '보관' if path.parent.name.startswith('history-') else r['status']
        return dict(summary=f"{r['goal']}\n담당 {role} · {step}/8 · {state}",
                    active=path.parent==agents.ROOT/ops.digest(str(root)))
    tasks = path/'tasks'
    if not tasks.is_symlink() and (tasks/'_templates').is_dir():
        for item in tasks.iterdir():
            if item.name[11:]==row['branch'] and item.name[4:5]=='-' and item.name[10:11]=='-':
                fields = {}
                if not item.is_symlink():
                    text = runtime.read(item/'README.md')
                    if text.startswith('---\n'):
                        for line in text[4:].split('\n---\n',1)[0].splitlines():
                            key,_,value = line.partition(':')
                            if key in ('status','owner','assignee','agent'):
                                fields[key] = value.partition('#')[0].strip()[:100]
                owner = fields.get('assignee') or fields.get('owner') or fields.get('agent') or '미지정'
                return dict(summary=f"Herdr · {item.name}\n담당 {owner} · {fields.get('status') or '상태 미확인'}",active=False)
    return None


def protection(root,path,row,files,linked):
    if row['primary']:
        return '기본 워크트리'
    if row['locked']:
        return '잠긴 워크트리'
    if linked or agents.ROOT in path.parents or row['branch'].startswith('maru/'):
        return '연결된 작업 및 보관 기록 유지'
    if files:
        return '변경 파일 또는 미추적 파일 있음'
    if not row['commit'] or not git(path,'branch','--show-current'):
        return '브랜치 확인 필요'
    if not git(root,'branch','--show-current'):
        return '기본 브랜치 확인 필요'
    admin = Path(git(path,'rev-parse','--absolute-git-dir'))
    if any((admin/name).exists() for name in ('index.lock','HEAD.lock','MERGE_HEAD','CHERRY_PICK_HEAD',
            'REVERT_HEAD','rebase-merge','rebase-apply','sequencer','BISECT_START','locked')):
        return 'Git 작업 진행 중'
    if portfolio.local_git(root,'merge-base','--is-ancestor',git(path,'rev-parse','HEAD'),'HEAD').returncode:
        return '기본 워크트리 HEAD에 미병합'
    return ''


def code_state(root,row,path):
    key = registration(root,path)
    branch = git(path,'branch','--show-current')
    revision = git(path,'rev-parse','--verify','HEAD') if row['commit'] else ''
    require((not branch or branch==row['branch']) and revision.startswith(row['commit']),
            '브랜치가 변경되었습니다. 다시 확인하세요.')
    files,conflicts,count = changes(path)
    upstream = portfolio.local_git(path,'rev-parse','--abbrev-ref','--symbolic-full-name','@{upstream}')
    remote = '추적 브랜치 없음 또는 조회 불가'
    if not upstream.returncode:
        ahead,behind = git(path,'rev-list','--left-right','--count','HEAD...@{upstream}').split()
        remote = f'{upstream.stdout.strip()} · 앞섬 {ahead} · 뒤처짐 {behind}'
    return dict(path=str(path),key=key,revision=revision,branch=branch,count=count,
                conflicts=conflicts,remote=remote),files


def detail(root,row):
    path = checkout(root,row)
    code,files = code_state(root,row,path)
    linked = task(root,path,row)
    commit = git(path,'log','-1','--format=%h · %an · %cs%n%s') if row['commit'] else '첫 커밋 전'
    return dict(commit=commit,files=files,code=code,task=linked,
                protected=protection(root,path,row,files,linked))


def related(root,rows,paths):
    selected = {portfolio.path_key(path) for path in paths}
    result = []
    for row in rows:
        if portfolio.path_key(row['path']) not in selected:
            continue
        try:
            code,_ = code_state(root,row,checkout(root,row))
            result.append(code)
        except (OSError,ValueError,subprocess.TimeoutExpired):
            # A stale registration must not fall back to the primary checkout.
            continue
    return result


def diff(root,path,row):
    # Read only a bounded local preview. Do not invoke configured diff drivers.
    args = ['diff','--no-ext-diff','--no-textconv','--no-color','--no-renames','--ignore-submodules=all']
    if row['commit']:
        args.append('HEAD')
    previews = [('작업 폴더 · 추적 파일',args)]
    if row['commit'] and not row['primary']:
        head = git(root,'rev-parse','HEAD')
        previews.append(('기본 워크트리와 갈라진 이후 커밋',args[:-1]+[head+'...HEAD']))
    blocks = []
    for label,cmd in previews:
        with subprocess.Popen(['/usr/bin/git','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null',
                '-c','core.quotePath=false','-C',path,*cmd,'--'],stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,env=dict(HOME=str(w.HOME),PATH='/usr/bin:/bin',
                GIT_OPTIONAL_LOCKS='0',GIT_NO_LAZY_FETCH='1',GIT_ALLOW_PROTOCOL='')) as proc:
            try:
                data = subprocess.run(['/usr/bin/head','-c','65537'],stdin=proc.stdout,capture_output=True,
                                      timeout=6,check=True).stdout
                proc.stdout.close()
                code = proc.wait(timeout=2)
            finally:
                if proc.poll() is None:
                    proc.kill()
        text = data[:65536].decode(errors='replace')
        if len(data)>65536:
            text += '\n… 64 KiB까지만 표시'
        elif code:
            text = '비교 불가 · '+text[:500]
        blocks.append(label+'\n'+(text or '변경 없음'))
    return dict(message='\n\n'.join(blocks))


def action(root,rows,key,value,token):
    page = studio.Page('project-trees',root,value)
    page.row('워크트리',value)
    if key=='create':
        require(not value.startswith('maru/'),'maru/는 단계별 작업에 예약된 브랜치입니다.')
        require(0<len(value)<=100 and not value.startswith('-') and not value.startswith('@{') and
                git(root,'check-ref-format','--branch',value)==value,'새 브랜치 이름을 확인하세요.')
        path = root.parent/(root.name+'-'+value.replace('/','-'))
        require(not path.exists() and not path.is_symlink() and
                all(portfolio.path_key(path)!=portfolio.path_key(row['path']) for row in rows),
                '이미 등록된 경로 또는 폴더입니다.')
        require(portfolio.local_git(root,'show-ref','--verify','--quiet','refs/heads/'+value).returncode==1,
                '이미 존재하는 브랜치이거나 참조 확인에 실패했습니다.')
        base = portfolio.local_git(root,'rev-parse','--verify','--quiet','HEAD^{commit}')
        require(base.returncode==0,'기본 워크트리의 기준 커밋을 확인할 수 없습니다. 첫 커밋 전이라면 먼저 커밋한 뒤 다시 시도하세요.')
        head = base.stdout.strip()
        def create():
            agents.git(root,'worktree','add','-b',value,str(path),head)
            return '워크트리 생성 완료 · '+str(path)
        page.action(key,'생성',f'{value}\n{path}\n기준 {head}\n커밋하지 않은 변경은 복사하지 않습니다.',create,root.stat().st_ino)
    else:
        row = next((r for r in rows if r['path']==value),None)
        require(row,'등록된 워크트리를 선택하세요.')
        path = checkout(root,row)
        identity = registration(root,path)
        state = [identity,row]
        if key=='remove':
            files,_,_ = changes(path,ignored=True)
            require(not files,'변경·미추적·무시된 파일이 있어 삭제할 수 없습니다.')
            reason = protection(root,path,row,files,task(root,path,row))
            require(not reason,reason)
            require(all(line.startswith('H ') for line in git(path,'ls-files','-v','-z').split('\0') if line),
                    '숨겨진 변경 가능성이 있어 삭제할 수 없습니다.')
            head = git(path,'rev-parse','HEAD')
            origin = git(root,'rev-parse','HEAD')
            def remove():
                require(registration(root,path)==identity and git(path,'rev-parse','HEAD')==head and
                        git(root,'rev-parse','HEAD')==origin and git(path,'branch','--show-current')==row['branch'] and
                        not changes(path,ignored=True)[0],'워크트리 상태가 변경되었습니다. 다시 확인하세요.')
                agents.git(root,'worktree','remove','--',str(path))
                return '워크트리 삭제 완료 · 브랜치는 유지했습니다.'
            page.action(key,'삭제',f"{row['branch']} · {head}\n{path}\n기본 HEAD {origin}에 병합됨\n작업 폴더만 삭제하고 브랜치는 유지합니다.",remove,[state,head,origin])
            check_panes(path)
            with sprint_guard(path,identity):
                return page.execute(key,token)
        else:
            require(key in ('herdr','omp','terminal'),'실행 옵션을 확인하세요.')
            binary = shutil.which(key) if key!='terminal' else '/usr/bin/open'
            require(binary and Path(binary).is_absolute(),'실행 도구 설치를 확인하세요.')
            import session_permissions as permissions
            mode = permissions.effective(root) if key=='omp' else None
            state.append(mode)
            def launch():
                if key=='terminal':
                    w.run('/usr/bin/open','-a','Terminal',path)
                    return '터미널 실행 요청 완료'
                return w.launch_terminal(key,'ghostty',path,binary,permission=mode)
            notice = '\n병렬 활동 목록에 도구·소스 파일명·보고된 사용량을 기록합니다.' if key=='omp' and mode!='read' else ''
            page.action(key,'실행',f'{path}\n{key} · 신뢰하는 프로젝트에서만 실행하세요.'+notice,launch,[state,binary])
    return page.execute(key,token)


def main(args):
    require(len(args)>=2,'project-trees status/related/diff/plan/apply <프로젝트 경로>')
    verb,folder,*params = args
    root = Path(folder)
    require(root.is_absolute() and root.resolve()==root and not root.name.startswith('.') and
            portfolio.project_group(root) in studio.policy()['projects'] and
            (root/'.git').is_dir() and not (root/'.git').is_symlink(),'등록한 프로젝트의 기본 Git 폴더를 선택하세요.')
    if verb=='apply':
        require(len(params)==3 and params[2],'승인을 다시 확인하세요.')
        with w.package_change():
            return action(root,portfolio.worktrees(root),*params)
    rows = portfolio.worktrees(root)
    if verb=='related':
        return related(root,rows,params)
    if verb=='plan' and len(params)==2:
        return action(root,rows,*params,None)
    require(verb in ('status','diff') and len(params)<=1,'조회 옵션을 확인하세요.')
    selected = params[0] if params else next(r['path'] for r in rows if r['primary'])
    row = next((r for r in rows if r['path']==selected),None)
    require(row,'등록된 워크트리가 아닙니다. 워크트리를 다시 선택하세요.')
    if verb=='diff':
        return diff(root,checkout(root,row),row)
    result = dict(trees=rows,selected=row['path'])
    try:
        result['detail'] = detail(root,row)
    except (OSError,ValueError,subprocess.TimeoutExpired) as e:
        result['warning'] = str(e)
    return result


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError,KeyError,subprocess.SubprocessError) as error:
        sys.exit(str(error))
