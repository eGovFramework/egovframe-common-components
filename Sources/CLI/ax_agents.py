"""Role handoffs, isolated worktrees and explicit review gates."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import time
import network
import ops
import portfolio
import runtime
import workbench as w
from workbench import require

ROOT = ops.ROOT/"runs"
ROLES = ("Planner","Architect","Developer","Tester","Reviewer","Security","Documenter","Operator")
STAGES = ("계획","설계","구현","테스트","리뷰","보안 점검","문서화","운영 준비")
TESTS = {"test":"python3 -B -m unittest","package.json":"npm test","pom.xml":"mvn test",
         "gradlew":"./gradlew test","mvnw":"./mvnw test","pyproject.toml":"python3 -m pytest"}


def git(folder,*args):
    p = subprocess.run(["/usr/bin/git","-c","core.hooksPath=/dev/null","-c","core.fsmonitor=false",
                        "-C",folder,*args],capture_output=True,text=True,errors="replace",timeout=45,
                        stdin=subprocess.DEVNULL,env=dict(HOME=str(w.HOME),PATH="/usr/bin:/bin",
                        GIT_NO_LAZY_FETCH="1",GIT_TERMINAL_PROMPT="0",GIT_ALLOW_PROTOCOL=""))
    require(p.returncode==0,p.stderr[-500:] or "Git 작업을 확인하세요.")
    return p.stdout.strip()


def persist(base,record):
    runtime.write(base/"task.json",json.dumps(record,ensure_ascii=False))
    lines = ["# "+record["goal"],"",record["status"],""]
    lines += ["- ["+("x" if i<record["step"] else " ")+"] "+role for i,role in enumerate(ROLES)]
    lines += ["","## 실행 기록"]+record["log"]
    runtime.write(base/"PROGRESS.md","\n".join(lines)+"\n")


def start(folder,goal,origin,head):
    require(goal and len(goal)<=500,"500자 이내의 작업 목표를 입력하세요.")
    require(Path(git(folder,"rev-parse","--show-toplevel")).resolve()==folder,"저장소 루트를 선택하세요.")
    base = ROOT/ops.digest(str(folder))
    require(not (base/"task.json").exists(),"진행 중인 작업이 있습니다.")
    branch = "maru/"+ops.stamp()
    base.mkdir(parents=True,exist_ok=True)
    git(folder,"worktree","add","-b",branch,str(base/"work"),head)
    persist(base,dict(goal=goal,step=0,status="진행",failures=0,branch=branch,origin=origin,head=head,log=[],tested=""))
    return str(base/"work")


def run_job(base,record,cmd,role):
    require(record["status"]=="진행" and record["failures"]<3,"일시 중지 상태입니다.")
    path = base/"work"
    original = git(path,"rev-parse","HEAD")
    log = base/(ops.stamp()+".txt")
    t = time.monotonic()
    with log.open("xb") as out:
        proc = subprocess.Popen(cmd,cwd=path,stdout=out,stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL,start_new_session=True,env=dict(os.environ,PATH=str(w.HOME/".local/share/mise/shims")+":"+os.environ["PATH"],MISE_AUTO_INSTALL="false"))
        try:
            code = proc.wait(timeout=600)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid,signal.SIGKILL)
            proc.wait()
            code = 124
    record["log"].append(f"{log.name} · {role} · 종료 {code} · {int(time.monotonic()-t)}초")
    record["failures"] = record["failures"]+1 if code else 0
    if record["failures"]>=3:
        record["status"]="중지"
    record["tested"]=""
    if role=="test" and not code and original==git(path,"rev-parse","HEAD") and not dirty(path):
        record["tested"]=git(path,"rev-parse","HEAD")
    persist(base,record)
    return f"종료 {code} · "+str(log)


def dirty(path):
    return git(path,"status","--porcelain","--untracked-files=normal","--ignore-submodules=none")


def transition(base,record,action):
    if action=="advance":
        require(record["status"]=="진행" and record["step"]<len(ROLES),"단계 확인 필요")
        if ROLES[record["step"]]=="Tester":
            require(record["tested"]==git(base/"work","rev-parse","HEAD") and not dirty(base/"work"),
                    "먼저 변경을 커밋하고 검증하세요.")
        record["step"]+=1
    elif action=="pause":
        record["status"]="중지"
    elif action=="resume":
        record.update(status="진행",failures=0)
    record["log"].append(ops.stamp()+" · "+action)
    persist(base,record)
    return "진행 기록 저장 완료"


def merge(folder,base,r,expected):
    path = base/"work"
    require(r["step"]==len(ROLES) and r["status"]=="진행" and expected==r["tested"] and
            expected==git(path,"rev-parse","HEAD") and r["branch"]==git(path,"branch","--show-current")
            and r["origin"]==git(folder,"branch","--show-current") and r["head"]==git(folder,"rev-parse","HEAD") and
            not dirty(folder) and not dirty(path),
            "워크트리 또는 기준 브랜치 변경 · 커밋과 재검증 필요")
    git(folder,"merge-base","--is-ancestor",r["head"],expected)
    git(folder,"merge","--ff-only","--no-overwrite-ignore",expected)
    r["status"]="병합 완료"
    persist(base,r)
    return "병합 완료 · 작업 기록과 워크트리는 유지했습니다."


def panel(page):
    folder = page.folder
    apps = [name for name in (*w.SESSION_TOOLS,"hermes") if shutil.which(name)]
    page.row("실행 도구",", ".join(apps) or "도구 없음")
    if not folder or not (folder/".git").exists():
        page.row("작업 시작","저장소 루트 폴더를 선택하세요.")
        return
    page.row("MCP 구성","선언 파일 있음 · 실행하지 않음" if (folder/".mcp.json").is_file() else "프로젝트 선언 미감지")
    base = ROOT/ops.digest(str(folder))
    path = base/"work"
    if not (base/"task.json").exists():
        page.row("신규 작업",str(folder))
        page.row("8단계 승인 순서"," → ".join(STAGES))
        requested = getattr(page,"request","")=="start"
        base_commit = portfolio.local_git(folder,"rev-parse","--verify","--quiet","HEAD^{commit}")
        origin = git(folder,"branch","--show-current") if not base_commit.returncode else ""
        if not origin:
            reason = ("기준 커밋을 확인할 수 없습니다. 첫 커밋을 만든 뒤 새로고침하세요."
                      if base_commit.returncode else "기준 브랜치를 먼저 선택하세요.")
            require(not requested,reason)
            page.row("워크트리 준비",reason)
            return
        head = base_commit.stdout.strip()
        message = (f"{folder}\n{origin} · {head}\n{page.name}\n커밋한 내용만 분리합니다."
                   if requested else "작업 목표를 입력하세요.")
        page.action("start","워크트리 생성",message,lambda:start(folder,page.name,origin,head),folder.stat().st_ino)
        return
    r = json.loads(runtime.read(base/"task.json"))
    step = r["step"]
    role = ROLES[step] if step<len(ROLES) else "병합"
    page.row(f"{r['status']} · {step}/8 승인",r["goal"]+"\n"+r["branch"]+" → "+r["origin"]+"\n"+str(path))
    page.action("open","기록 보기",str(base),lambda:w.run("/usr/bin/open",base))
    progress = []
    for i,(name,owner) in enumerate(zip(STAGES,ROLES)):
        state = "승인 완료" if i<step else "현재" if i==step else "대기"
        progress.append(f"{i+1}. {name} · {owner}  —  {state}")
    page.row("단계별 담당","\n".join(progress))
    if r["log"]:
        page.row("최근 기록 · 연속 실패 "+str(r["failures"])+"/3","\n".join(r["log"][-5:]))
    if r["status"]=="중지":
        page.action("resume","재개","실패 원인을 검토하고 재시도 횟수를 초기화합니다.",lambda:transition(base,r,"resume"),r)
        return
    if r["status"]=="병합 완료":
        page.action("archive","기록 보관","워크트리를 유지하고 다음 작업을 허용합니다.",
                    lambda:archive(base,r),r)
        return
    head = git(path,"rev-parse","HEAD")
    changes = dirty(path)
    verified = not changes and head==r["tested"]
    page.row("현재 단계 · "+(STAGES[step] if step<len(STAGES) else "병합"),
             head[:12]+" · "+("테스트 통과" if verified else "검증 필요")+
             ("\n"+changes[:1600] if changes else " · 변경 없음"))
    page.action("pause","일시 중지","다음 단계를 중지합니다.",lambda:transition(base,r,"pause"),r)
    if step<len(ROLES):
        page.action("advance",STAGES[step]+" 승인",f"{role} · {r['goal']}\n{head}\n결과를 검토하고 다음 단계로 이동합니다.",
                    lambda:transition(base,r,"advance"),[r,head,changes])
    elif verified:
        page.action("merge","병합",f"{r['branch']} → {r['origin']}\n검증된 커밋만 빠른 병합합니다. {head}",lambda:merge(folder,base,r,r["tested"]),r)
    profile,opts = network.read_profile()
    if "omp" in apps and profile=="personal" and opts["valid"] and step<len(ROLES):
        tools = "read,grep,find,ls"+(",edit,write" if role in ("Developer","Documenter") else "")
        prompt = role+" · "+r["goal"]+"\n"+page.name
        page.row("OMP · "+role,"도구 "+tools+" · 최대 10분 · 연속 3회 실패 시 중지")
        page.action("run","OMP 재시도" if r["failures"] else "OMP 실행",prompt+"\nOMP에 설정된 모델로 작업 내용과 열람한 코드가 전달될 수 있습니다. 비용 및 수정 범위를 확인하세요.",
                    lambda:run_job(base,r,[shutil.which("omp"),"--no-session","--no-tools","--tools="+tools,"-p",prompt],role),r)
    page.row("검증","신뢰하는 프로젝트만 실행하세요. 병합 전 모든 변경을 워크트리에 커밋해야 합니다.")
    for filename,command in TESTS.items():
        if (filename=="test" and any(path.glob("test*.py"))) or (path/filename).is_file():
            page.action("test-"+filename,command,"프로젝트 코드와 의존성 실행 · "+command,
                        lambda cmd=command:run_job(base,r,cmd.split(),"test"),r)
    if not page.rows[-1]["buttons"]:
        page.row("테스트 명령 없음","현재 워크트리에서 지원하는 프로젝트 선언을 찾지 못했습니다. 검증 전에는 병합할 수 없습니다.")


def archive(base,record):
    # Keep the worktree path registered even after the run is archived.
    location = ROOT/("history-"+ops.stamp())
    location.mkdir()
    git(base/"work","worktree","move",str(base/"work"),str(location/"work"))
    for file in base.iterdir():
        file.rename(location/file.name)
    return str(location)
