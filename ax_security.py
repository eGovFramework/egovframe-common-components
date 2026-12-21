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


def aggregate(days):
    today = date.today()
    totals = {name:[0,0] for name in TOOLS}
    for file in ROOT.glob("*.summary"):
        row = json.loads(runtime.read(file))
        if 0<=(today-date.fromisoformat(row["date"])).days<days:
            require(row["tool"] in TOOLS and type(row["count"]) is int,"보안 집계 형식 확인 필요")
            target = totals[row["tool"]]
            target[0]+=1
            target[1]+=row["count"]
    return totals


def report(days):
    require(days in (1,7,30),"기간 오류")
    rows = aggregate(days)
    warnings = [json.loads(runtime.read(p)) for p in ROOT.glob("*.summary")]
    flagged = sum(1 for r in warnings if r.get("warning") and 0<=(date.today()-date.fromisoformat(r["date"])).days<days)
    directory = ROOT/"reports"/(ops.stamp()+"-"+str(days)+"d")
    directory.mkdir(parents=True,exist_ok=False)
    result = dict(days=days,warnings=flagged,totals=rows,antivirus=antivirus.health())
    runtime.write(directory/"summary.json",json.dumps(result,ensure_ascii=False,indent=2))
    with (directory/"summary.csv").open("w",newline="") as out:
        csv.writer(out).writerows([["tool","runs","total"]]+[[k,*v] for k,v in rows.items()])
    lines = [f"# MARU · 최근 {days}일 공급망 점검","",
             "검사 횟수가 0이면 미검사입니다. 누적 건수에는 반복 결과가 포함됩니다.",""]
    lines += [f"경고 포함 검사 {flagged}회 · 의존성 누락 가능성 확인 필요"]
    lines += [f"- {TOOLS[k]} · {num}회 · 누적 {count}" for k,(num,count) in rows.items()]
    lines += ["","## ClamAV · 최근 30회 이내 기록",*result["antivirus"]]
    text = "\n".join(lines)+"\n"
    runtime.write(directory/"summary.md",text)
    cups = Path("/usr/sbin/cupsfilter")
    if cups.is_file():
        pdf = subprocess.run([cups,"-i","text/plain","-m","application/pdf","-"],input=text.encode(),
                             capture_output=True,timeout=15)
        if pdf.returncode==0 and pdf.stdout.startswith(b"%PDF"):
            (directory/"summary.pdf").write_bytes(pdf.stdout)
    return str(directory)


def panel(page):
    import studio
    for name in studio.policy().get("security",[]):
        studio.formula(page,name)
        if page.folder and studio.scanner_ready(name):
            page.action("scan-"+name,"검사",TOOLS[name]+" · "+str(page.folder)+" · 로컬 보고서 생성",
                        lambda tool=name:scan(tool,page.folder),studio.identity(name))
    page.row("보고서","검사 횟수와 누적 결과를 집계합니다. Trivy는 사전 준비한 로컬 DB가 필요합니다.")
    for days in (1,7,30):
        page.action("report-"+str(days),str(days)+"일",str(days)+"일 요약을 이 Mac에 저장합니다.",
                    lambda n=days:report(n))
    if ROOT.is_dir():
        page.action("folder","폴더 열기",str(ROOT),lambda:w.run("/usr/bin/open",ROOT))
    for record in sorted(ROOT.glob("*.summary"),reverse=True)[:5]:
        item = json.loads(runtime.read(record))
        page.row(TOOLS[item["tool"]],item["date"]+" · "+str(item["count"])+" · "+item["project"]+(" · 경고" if item.get("warning") else ""))


if __name__=="__main__":
    print(report(7))
