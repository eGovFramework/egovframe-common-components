"""On-demand, offline-only dependency and secret checks; redacted local summaries."""
import csv
from datetime import date,timedelta
import json
import os
from pathlib import Path
import subprocess
import tempfile
import antivirus
import ops
import runtime
import workbench as w
from workbench import require

ROOT = ops.ROOT/"supply"
TOOLS = {"syft":"Syft · CycloneDX SBOM","gitleaks":"Gitleaks · 비밀정보","trivy":"Trivy · 의존성"}
TRIVY = ["--offline-scan","--skip-db-update","--skip-java-db-update","--skip-check-update",
         "--skip-version-check","--skip-vex-repo-update","--disable-telemetry"]


def scan(tool,folder):
    ROOT.mkdir(parents=True,exist_ok=True)
    program = w.BREW.parent/tool
    import studio
    require(tool in TOOLS and studio.scanner_ready(tool),"도구 설치를 확인하세요.")
    stamp = ops.stamp()
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        output = Path(temp)/"result.json"
        args = {
            "syft":["scan","dir:"+str(folder),"--source-name","project","-o","cyclonedx-json="+str(output)],
            "gitleaks":["dir",str(folder),"--redact=100","--report-format","json","--report-path",output,"--no-banner"],
            "trivy":["fs","--scanners","vuln","--format","json","--output",output,*TRIVY,folder]
        }[tool]
        env = dict(PATH="/usr/bin:/bin:/opt/homebrew/bin",HOME=str(w.HOME),SYFT_CHECK_FOR_APP_UPDATE="false")
        proc = subprocess.run([program,*args],cwd=temp,env=env,capture_output=True,stdin=subprocess.DEVNULL,timeout=360)
        if proc.returncode not in ((0,1) if tool=="gitleaks" else (0,)) or not output.is_file():
            raise ValueError(tool+" 검사 미완료 · "+("승인된 로컬 취약점 DB를 먼저 준비하세요." if tool=="trivy" else "버전과 파일 접근을 확인하세요."))
        require(output.stat().st_size<64*1024**2,"결과 크기 한도 초과")
        data = json.loads(output.read_text())
        if tool=="gitleaks":
            require(isinstance(data,list) and bool(data)==bool(proc.returncode),"검사 응답 불일치")
            count = len(data)
        elif tool=="syft":
            require(data["bomFormat"]=="CycloneDX","SBOM 형식 확인 필요")
            count = len(data.get("components",[]))
            output.replace(ROOT/(stamp+".cdx.json"))
        else:
            count = sum(len(row.get("Vulnerabilities") or []) for row in data.get("Results",[]))
            output.replace(ROOT/(stamp+".trivy.json"))
    warning = b"WARN" in proc.stderr or b"WARNING" in proc.stderr
    entry = dict(warning=warning,tool=tool,count=count,date=date.today().isoformat(),project=ops.digest(str(folder))[:12])
    runtime.write(ROOT/(stamp+".summary"),json.dumps(entry))
    return TOOLS[tool]+" · "+str(count)+("개 구성요소" if tool=="syft" else "건 발견")+(" · 경고 있음 · 전체 검사로 간주하지 마세요." if warning else "")


def summary_between(start,end):
    require(start<=end<=date.today(),"오늘까지의 시작일과 종료일을 확인하세요.")
    totals = {name:[0,0] for name in TOOLS}
    flagged = 0
    for file in ROOT.glob("*.summary"):
        row = json.loads(runtime.read(file))
        if start<=date.fromisoformat(row["date"])<=end:
            require(row["tool"] in TOOLS and type(row["count"]) is int and row["count"]>=0,
                    "보안 집계 형식 확인 필요")
            target = totals[row["tool"]]
            target[0]+=1
            target[1]+=row["count"]
            flagged+=int(bool(row.get("warning")))
    scans=dict(clear=0,alert=0,empty=0,partial=0,updateFailed=0)
    low,high=start.strftime("%Y%m%d"),end.strftime("%Y%m%d")
    for file in antivirus.REPORTS.glob("*.txt"):
        if not file.name[:8].isdigit() or not low<=file.name[:8]<=high:
            continue
        if file.is_symlink() or not file.is_file():
            continue
        with file.open(errors="replace") as f:
            _,title,notice=[f.readline(1024).strip() for _ in range(3)]
        if title.endswith("개 검사 · 탐지 없음"):
            kind="clear"
        elif title.startswith("탐지"):
            kind="alert"
        else:
            kind="empty" if title=="검사한 파일 없음" else "partial"
        scans[kind]+=1
        scans["updateFailed"]+=int("실패" in notice)
    return dict(start=start.isoformat(),end=end.isoformat(),days=(end-start).days+1,
                totals=totals,warnings=flagged,scans=scans,antivirus=antivirus.health())


def markdown(result):
    lines=["# MARU · 보안 점검",f"{result['start']} ~ {result['end']} · {result['days']}일","",
           "## 공급망 검사","검사 횟수가 0이면 미검사입니다. 누적 건수에는 반복 결과가 포함됩니다.",
           "| 점검 도구 | 실행 | 누적 결과 |","| --- | --- | --- |"]
    for key,(runs,count) in result["totals"].items():
        outcome=str(count)+("개 구성요소" if key=="syft" else "건 발견") if runs else "미검사"
        lines.append(f"| {TOOLS[key]} | {runs}회 | {outcome} |")
    if result["warnings"]:
        lines.append(f"> 경고 포함 검사 {result['warnings']}회 · 검사 누락 가능성을 확인하세요.")
    av=result["scans"]
    lines.extend(["","## 다운로드 폴더 · 선택 기간",
                  f"- 탐지 없음 {av['clear']}회 · 대상 없음 {av['empty']}회",
                  f"- 탐지 또는 한도 초과 {av['alert']}회 · 미완료 {av['partial']}회 · 갱신 실패 {av['updateFailed']}회",
                  "","## ClamAV · 현재 상태와 최근 30회 (기간 외 포함)",*result["antivirus"]])
    return "\n".join(lines)+"\n"


def save_report(result):
    directory = ROOT/"reports"/(ops.stamp()+"-"+str(result["days"])+"d")
    directory.mkdir(parents=True,exist_ok=False)
    runtime.write(directory/"summary.json",json.dumps(result,ensure_ascii=False,indent=2))
    with (directory/"summary.csv").open("w",newline="") as out:
        csv.writer(out).writerows([["tool","runs","total"]]+[[k,*v] for k,v in result["totals"].items()])
    text = markdown(result)
    runtime.write(directory/"summary.md",text)
    cups = Path("/usr/sbin/cupsfilter")
    if cups.is_file():
        pdf = subprocess.run([cups,"-i","text/plain","-m","application/pdf","-"],input=text.encode(),
                             capture_output=True,timeout=15)
        if pdf.returncode==0 and pdf.stdout.startswith(b"%PDF"):
            (directory/"summary.pdf").write_bytes(pdf.stdout)
    return str(directory)


def report(days):
    require(days in (1,7,30),"기간 오류")
    today=date.today()
    return save_report(summary_between(today-timedelta(days=days-1),today))


def command(args):
    import sys
    try:
        require(len(args)==3 and args[0] in ("preview","export"),
                "maru security preview|export YYYY-MM-DD YYYY-MM-DD")
        result=summary_between(date.fromisoformat(args[1]),date.fromisoformat(args[2]))
        saved=save_report(result) if args[0]=="export" else None
        print(json.dumps(dict(markdown=markdown(result),saved=saved),ensure_ascii=False))
    except (OSError,ValueError,KeyError,TypeError,subprocess.TimeoutExpired) as error:
        sys.exit("보안 보고서의 날짜와 로컬 검사 기록을 확인하세요. "+str(error))


def panel(page):
    import studio
    roles = {
        "syft": ("SBOM 생성", "패키지와 버전을 CycloneDX 목록으로 저장합니다. 구성요소 수는 취약점 수가 아닙니다."),
        "gitleaks": ("비밀정보 검사", "현재 파일에서 노출된 키와 토큰을 찾습니다. Git 이력은 검사하지 않으며 탐지 건수만 남깁니다."),
        "trivy": ("취약점 검사", "의존성의 알려진 취약점을 찾습니다. 승인된 로컬 DB가 필요하며 검사 중에는 DB를 갱신하지 않습니다."),
    }
    for name in studio.policy().get("security",[]):
        label, role = roles[name]
        ready = studio.formula(page,name)
        page.rows[-1].update(role=role,warning=name=="trivy")
        if page.folder and ready:
            page.action("scan-"+name,label,f"{TOOLS[name]} · {page.folder}\n{role}\n오프라인으로 실행하고 결과를 이 Mac에 저장합니다.",
                        lambda tool=name:scan(tool,page.folder),studio.identity(name))
    page.row("기간별 요약","선택한 폴더와 관계없이 오늘을 포함한 모든 프로젝트의 기록을 합산합니다. 반복 검사도 포함됩니다.")
    page.rows[-1].update(kind="report")
    for days in (1,7,30):
        page.action("report-"+str(days),str(days)+"일 요약",f"모든 프로젝트의 최근 {days}일 요약을 이 Mac에 저장합니다.",
                    lambda n=days:report(n))
    if ROOT.is_dir():
        page.action("folder","결과 폴더 열기",str(ROOT),lambda:w.run("/usr/bin/open",ROOT))
    for record in sorted(ROOT.glob("*.summary"),reverse=True)[:5]:
        item = json.loads(runtime.read(record))
        tool, count = item["tool"], item["count"]
        result = f"구성요소 {count}개" if tool=="syft" else f"탐지 {count}건"
        warning = bool(item.get("warning"))
        detail = f"{item['date']} · 프로젝트 {item['project']} · {result}"
        if warning:
            detail += "\n경고 · 일부 항목이 누락됐을 수 있습니다. 전체 검사로 간주하지 마세요."
        page.row(TOOLS[tool],detail)
        page.rows[-1].update(kind="history",warning=warning)


if __name__=="__main__":
    print(report(7))
