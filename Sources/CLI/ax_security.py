"""Offline scans, separately approved Trivy DB downloads and redacted local summaries."""
import csv
import ctypes
from dataclasses import dataclass
from datetime import date,datetime,timedelta,timezone
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import antivirus
import network
import ops
import runtime
import workbench as w
from workbench import require

ROOT = ops.ROOT/"supply"
TOOLS = {"syft":"Syft · CycloneDX SBOM","gitleaks":"Gitleaks · 비밀정보","trivy":"Trivy · 의존성"}
TRIVY_COMMON = ["--config","","--skip-java-db-update","--skip-check-update",
                "--skip-version-check","--skip-vex-repo-update","--disable-telemetry"]
TRIVY = ["--offline-scan","--skip-db-update",*TRIVY_COMMON]
DB_REPOSITORY = "ghcr.io/aquasecurity/trivy-db:2"
DB_BLOCKED = "DB 경로·소유권·파일 구성을 확인하세요. 링크나 다른 자료가 있는 폴더는 변경하지 않습니다."
DB_FAILED = "Trivy DB 갱신 실패 · 기존 DB를 유지했습니다. 연결과 디스크 여유 공간을 확인한 뒤 다시 승인하세요."
WARNINGS = {
    "db_due":"검사 당시 DB 갱신 기한 경과 · 승인된 DB를 갱신한 뒤 다시 검사하세요.",
    "db_changed":"검사 중 DB 변경 · 로컬 DB를 확인하고 다시 검사하세요.",
    "severity":"심각도 출처 차이 · 공급사 권고와 수정 버전을 대조하세요.",
    "java":"Java 의존성 분석 제한 · 승인된 로컬 Java DB와 Maven 의존성 정보를 확인하세요.",
    "dependencies":"의존성 분석 제한 · 잠금 파일과 로컬 의존성 정보를 확인하세요.",
    "python_license":"Python 라이선스 검사 생략 · site-packages를 찾지 못했습니다. 프로젝트의 가상환경과 설치된 패키지 경로를 확인하세요. 이 경고 자체는 취약점 탐지가 아닙니다.",
    "deprecated":"지원 종료 예정인 형식 또는 옵션 · 도구 버전과 지원 형식을 확인하세요.",
    "access":"파일 접근 제한 · 검사 대상과 읽기 권한을 확인하세요.",
    "other":"도구 경고 · 원인 미확인. 검사 범위와 도구 버전을 확인한 뒤 다시 검사하세요.",
    "legacy":"이전 검사 경고 · 원인 미기록. 현재 DB 상태만으로 당시 원인을 판단할 수 없습니다. 같은 폴더를 다시 검사하세요.",
}
FOLLOW_UP = {
    "trivy":"로컬 결과에서 심각도와 수정 버전을 확인하고 의존성을 보완한 뒤 다시 검사하세요.",
    "gitleaks":"실제 키인지 로컬에서 확인하세요. 노출된 키는 즉시 폐기·교체하고 파일과 Git 이력도 점검하세요.",
}


@dataclass(frozen=True)
class Database:
    state: str
    detail: str
    revision: str
    exists: bool

    @property
    def usable(self):
        return self.state in ("current","due")


def cache_dir():
    return w.HOME/"Library/Caches/trivy"


def db_time(value):
    # Go writes RFC3339Nano; the system Python accepts at most six fractional digits.
    require(isinstance(value,str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)",value),
            "DB 시각 확인 필요")
    value = re.sub(r"\.(\d+)",lambda match:"."+match[1][:6].ljust(6,"0"),value)
    return datetime.fromisoformat(value.replace("Z","+00:00")).astimezone(timezone.utc)


def database(cache):
    folder = cache/"db"
    try:
        # Don't follow redirects, or exchange a directory holding unrelated data.
        current = w.HOME
        for part in folder.relative_to(w.HOME).parts:
            current /= part
            info = current.lstat()
            require(stat.S_ISDIR(info.st_mode) and info.st_uid==os.getuid() and not info.st_mode & 0o022,DB_BLOCKED)
        files = {}
        for path in folder.iterdir():
            info = path.lstat()
            require(path.name in ("trivy.db","metadata.json") and stat.S_ISREG(info.st_mode)
                    and info.st_nlink==1 and info.st_uid==os.getuid() and not info.st_mode & 0o022,DB_BLOCKED)
            files[path.name] = [info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns]
        raw = runtime.read(folder/"metadata.json")
        revision = ops.digest([folder.stat().st_ino,files,raw])
    except FileNotFoundError:
        return Database("missing","로컬 DB 없음 · 먼저 DB를 준비하세요.","",False)
    except (ValueError,OSError):
        return Database("blocked","로컬 DB 미확인 · "+DB_BLOCKED,"",False)
    if "trivy.db" not in files:
        return Database("missing","로컬 DB 없음 · 먼저 DB를 준비하세요.",revision,True)
    try:
        data = json.loads(raw)
        require(files["trivy.db"][1]>0 and isinstance(data,dict) and data.get("Version")==2,"DB 형식 확인 필요")
        updated,due = db_time(data["UpdatedAt"]),db_time(data["NextUpdate"])
        now = datetime.now(timezone.utc)
        require(updated<=now and updated<due,"DB 시각 확인 필요")
    except (ValueError,TypeError,KeyError,OverflowError,RecursionError):
        return Database("unknown","로컬 DB 미확인 · DB 파일과 버전·갱신 시각을 확인하세요.",revision,True)
    stale = now>=due
    text = "갱신 필요" if stale else "갱신 기한 내"
    detail = f"로컬 DB {text} · 배포 {updated:%Y-%m-%d %H:%M} · 다음 갱신 {due:%Y-%m-%d %H:%M} (UTC)"
    return Database("due" if stale else "current",detail,revision,True)


def download_restriction():
    try:
        profile,policy = network.read_profile()
        if profile!="personal" or not policy.get("valid") or not policy.get("github"):
            return "DB 다운로드 제한 · GitHub 연결이 허용된 개발환경 프로필이 필요합니다."
        file = w.HOME/".config/maru/fleet.json"
        if file.exists() or file.is_symlink():
            import ax_fleet
            if ax_fleet.validate(json.loads(runtime.read(file))).get("offline"):
                return "DB 다운로드 제한 · 기기 오프라인 모드입니다."
    except (ValueError,OSError,KeyError,TypeError):
        return "DB 다운로드 제한 · 네트워크 프로필과 기기 설정을 확인하세요."
    return ""


def exchange(source,target,replace):
    # macOS RENAME_SWAP retains the old DB for rollback. EXCL never overwrites a new DB.
    rename = ctypes.CDLL(None,use_errno=True).renamex_np
    if rename(os.fsencode(source),os.fsencode(target),2 if replace else 4):
        raise OSError(ctypes.get_errno(),"DB 교체 실패")


def update_db(previous,identity):
    import studio
    cache = cache_dir()
    recovery = False
    temp = None
    try:
        cache.mkdir(parents=True,exist_ok=True)
        temp = Path(tempfile.mkdtemp(dir=cache))
        args = [w.BREW.parent/"trivy","fs","--download-db-only","--db-repository",DB_REPOSITORY,
                "--cache-dir",temp,*TRIVY_COMMON]
        result = subprocess.run(args,cwd=temp,env=dict(HOME=str(temp),PATH="/usr/bin:/bin"),
                                stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=360)
        require(result.returncode==0,DB_FAILED)
        downloaded = database(temp)
        require(downloaded.state=="current","다운로드한 DB 형식·갱신 기한 미확인 · 기존 DB를 유지했습니다.")
        require(database(cache)==previous and studio.scanner_identity("trivy")==identity,
                "DB 또는 Trivy 변경 감지 · 교체하지 않았습니다. 새로고침하세요.")
        source,target = temp/"db",cache/"db"
        exchange(source,target,previous.exists)
        recovery = True
        installed = database(cache)
        if installed!=downloaded or (previous.exists and database(temp).revision!=previous.revision):
            exchange(target,source,previous.exists)
            recovery = False
            raise ValueError("DB 교체 후 확인 실패 · 이전 상태로 복구했습니다.")
        recovery = False
        return "Trivy DB 갱신 및 재확인 완료 · "+installed.detail+"\n기존 경고와 탐지는 해결 처리하지 않았습니다. 검사 폴더를 선택해 다시 검사하세요."
    except (OSError,subprocess.TimeoutExpired):
        if recovery:
            raise ValueError("DB 복구 확인 필요 · Trivy 캐시 안의 "+temp.name+" 폴더를 보존했습니다. 검사 전에 이전 DB를 확인하세요.") from None
        raise ValueError(DB_FAILED) from None
    finally:
        if temp and not recovery:
            shutil.rmtree(temp)


def warning_codes(stderr,tool,count):
    codes = set()
    for line in stderr.lower().splitlines():
        if not re.search(rb"\b(?:warn(?:ing)?|wrn)\b",line):
            continue
        # Gitleaks uses WRN even for its ordinary final detection count.
        if tool=="gitleaks" and count and re.search(rb"\bwrn\s+leaks found:\s*"+str(count).encode()+rb"\s*$",line):
            continue
        if b"severities from other vendors" in line:
            code = "severity"
        elif b"deprecated" in line:
            code = "deprecated"
        elif b"permission denied" in line or b"access denied" in line:
            code = "access"
        elif tool=="trivy" and b"site-packages" in line and b"not found" in line and b"license" in line:
            code = "python_license"
        elif re.search(rb"\b(java|pom|maven|jar)\b",line):
            code = "java"
        elif re.search(rb"dependenc|lock[ -]?file|package[ -]?manager",line):
            code = "dependencies"
        else:
            code = "other"
        codes.add(code)
    return codes


def scan(tool,folder,db=None):
    ROOT.mkdir(parents=True,exist_ok=True)
    program = w.BREW.parent/tool
    import studio
    require(tool in TOOLS and studio.scanner_ready(tool),"도구 설치를 확인하세요.")
    if tool=="trivy":
        require(db and db.usable and database(cache_dir())==db,"로컬 DB 변경 감지 · 다시 확인하세요.")
    stamp = ops.stamp()
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        output = Path(temp)/"result.json"
        args = {
            "syft":["scan","dir:"+str(folder),"--source-name","project","-o","cyclonedx-json="+str(output)],
            "gitleaks":["dir",str(folder),"--redact=100","--report-format","json","--report-path",output,"--no-banner"],
            "trivy":["fs","--scanners","vuln","--format","json","--output",output,"--cache-dir",cache_dir(),*TRIVY,folder]
        }[tool]
        env = dict(PATH="/usr/bin:/bin:/opt/homebrew/bin",HOME=str(w.HOME),SYFT_CHECK_FOR_APP_UPDATE="false")
        try:
            proc = subprocess.run([program,*args],cwd=temp,env=env,stdout=subprocess.DEVNULL,
                                  stderr=subprocess.PIPE,stdin=subprocess.DEVNULL,timeout=360)
        except (OSError,subprocess.TimeoutExpired):
            raise ValueError(tool+" 검사 미완료 · 실행 권한과 검사 범위를 확인하세요.") from None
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
            require(isinstance(data,dict) and data.get("SchemaVersion")==2,"Trivy 결과 형식 확인 필요")
            count = sum(len(row.get("Vulnerabilities") or []) for row in data.get("Results",[]))
            output.replace(ROOT/(stamp+".trivy.json"))
    codes = warning_codes(proc.stderr,tool,count)
    if tool=="trivy":
        if db.state=="due":
            codes.add("db_due")
        if database(cache_dir())!=db:
            codes.add("db_changed")
    entry = dict(warning=bool(codes),reasons=sorted(codes),tool=tool,count=count,date=date.today().isoformat(),project=ops.digest(str(folder))[:12])
    runtime.write(ROOT/(stamp+".summary"),json.dumps(entry))
    return TOOLS[tool]+" · "+history_detail(entry)


def report_date(value):
    if not isinstance(value,str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}",value):
        raise ValueError("날짜 형식 확인 필요")
    return date.fromisoformat(value)


def read_entry(file):
    try:
        entry = json.loads(runtime.read(file,errors="strict"))
        if (not isinstance(entry,dict) or not isinstance(entry.get("tool"),str) or entry["tool"] not in TOOLS
                or type(entry.get("count")) is not int or not 0<=entry["count"]<2**63):
            return None
        report_date(entry.get("date"))
    except (OSError,ValueError,RecursionError):
        return None
    project = entry.get("project")
    if not isinstance(project,str) or not re.fullmatch("[a-f0-9]{6,12}",project):
        entry["project"] = "미확인"
    reasons = entry.get("reasons")
    if isinstance(reasons,list):
        entry["reasons"] = sorted({key if isinstance(key,str) and key in WARNINGS else "other" for key in reasons})
    else:
        entry["reasons"] = []
    if entry.get("warning") and not entry["reasons"]:
        entry["reasons"] = ["legacy"]
    return entry


def history_detail(item):
    tool,count = item["tool"],item["count"]
    result = f"구성요소 {count}개" if tool=="syft" else f"탐지 {count}건"
    lines = [f"{item['date']} · 프로젝트 {item['project']} · {result}"]
    if count and tool in FOLLOW_UP:
        lines.append("조치 여부 미확인 · "+FOLLOW_UP[tool])
    lines.extend("경고 · "+WARNINGS[key] for key in item["reasons"])
    if item["reasons"]:
        lines.append("경고가 있는 결과를 전체 검사로 간주하지 마세요.")
    return "\n".join(lines)


def summary_between(start,end):
    require(start<=end<=date.today(),"오늘까지의 시작일과 종료일을 확인하세요.")
    totals = {name:[0,0] for name in TOOLS}
    flagged = excluded = 0
    reasons = {}
    first,last = start.isoformat(),end.isoformat()
    for file in ROOT.glob("*.summary"):
        row = read_entry(file)
        if row is None:
            excluded+=1
        elif first<=row["date"]<=last:
            target = totals[row["tool"]]
            target[0]+=1
            target[1]+=row["count"]
            flagged+=int(bool(row["reasons"]))
            for reason in row["reasons"]:
                reasons[reason] = reasons.get(reason,0)+1
    scans=dict(clear=0,alert=0,empty=0,partial=0,updateFailed=0)
    low,high=start.strftime("%Y%m%d"),end.strftime("%Y%m%d")
    for file in antivirus.REPORTS.glob("*.txt"):
        if not low<=file.name[:8]<=high or antivirus.report_date(file.name) is None:
            continue
        if file.is_symlink() or not file.is_file():
            continue
        with file.open(errors="replace") as f:
            f.readline(1024)
            title=f.readline(1024)
            notice=f.readline(1024)
        scans[antivirus.scan_kind(title)]+=1
        scans["updateFailed"]+=int("실패" in notice)
    return dict(start=first,end=last,days=(end-start).days+1,excluded=excluded,
                totals=totals,warnings=flagged,reasons=reasons,scans=scans,antivirus=antivirus.health())


def exclusion_notice(count):
    return f"읽을 수 없는 공급망 검사 기록 {count}건을 제외했습니다. 결과 폴더에서 원본을 확인하세요."


def markdown(result):
    lines=["# MARU · 보안 점검",f"{result['start']} ~ {result['end']} · {result['days']}일","","## 공급망 검사"]
    if result["excluded"]:
        lines.extend(["> 경고 · "+exclusion_notice(result["excluded"]),
                      "제외 건수는 기간 판정 전 전체 기록 기준입니다. 검사 횟수가 0이어도 미검사로 단정할 수 없습니다."])
    else:
        lines.append("검사 횟수가 0이면 미검사입니다.")
    lines.extend(["누적 건수에는 반복 결과가 포함됩니다.","| 점검 도구 | 실행 | 누적 결과 |","| --- | --- | --- |"])
    for key,(runs,count) in result["totals"].items():
        outcome=str(count)+("개 구성요소" if key=="syft" else "건 발견") if runs else ("기록 미확인" if result["excluded"] else "미검사")
        lines.append(f"| {TOOLS[key]} | {runs}회 | {outcome} |")
    if result["warnings"]:
        lines.append(f"> 경고 포함 검사 {result['warnings']}회 · 검사 누락 가능성을 확인하세요. 한 검사에 여러 경고 유형이 포함될 수 있습니다.")
        for key,count in sorted(result["reasons"].items()):
            lines.append(f"- {count}회 · {WARNINGS[key]}")
    for key,guide in FOLLOW_UP.items():
        if result["totals"][key][1]:
            lines.append(f"> {TOOLS[key]} · 조치 여부 미확인 · {guide}")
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
        try:
            start,end=report_date(args[1]),report_date(args[2])
        except ValueError:
            raise ValueError("시작일과 종료일에 실제 달력 날짜를 YYYY-MM-DD 형식으로 입력하세요.") from None
        result=summary_between(start,end)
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
        row = page.rows[-1]
        db = database(cache_dir()) if name=="trivy" else None
        if db:
            role += "\n"+db.detail
            row["status"] = {"current":"DB 기한 내","due":"DB 갱신 필요","missing":"DB 없음",
                             "unknown":"DB 미확인","blocked":"DB 미확인"}[db.state]
        row.update(role=role,warning=bool(db and db.state!="current"))
        if not ready:
            continue
        identity = studio.scanner_identity(name)
        if db and db.state not in ("blocked","current"):
            restriction = download_restriction()
            if restriction:
                row["detail"] += "\n"+restriction+" 승인된 로컬 DB를 준비하세요."
            else:
                preview = (db.detail+f"\n개발환경에서 {DB_REPOSITORY}에 연결해 취약점 DB만 다운로드합니다."
                           "\n~/Library/Caches/trivy/db를 교체합니다. 다운로드 및 검증에 추가 디스크 공간이 필요합니다."
                           "\n프로젝트를 검사하거나 전송하지 않습니다. Java DB와 과거 검사 기록은 변경하지 않습니다.")
                page.action("update-trivy-db","DB 갱신…",preview,lambda before=db,tool=identity:update_db(before,tool),
                            [identity,db.revision])
        if page.folder and (not db or db.usable):
            if db and db.state=="due":
                role += "\n기한이 지난 DB는 최근 취약점을 놓칠 수 있습니다. 먼저 DB를 갱신하세요."
            page.action("scan-"+name,label,f"{TOOLS[name]} · {page.folder}\n{role}\n오프라인으로 실행하고 결과를 이 Mac에 저장합니다.",
                        lambda tool=name,before=db:scan(tool,page.folder,before),[identity,db.revision if db else ""])
    page.row("기간별 요약","선택한 폴더와 관계없이 오늘을 포함한 모든 프로젝트의 기록을 합산합니다. 반복 검사도 포함됩니다.")
    page.rows[-1].update(kind="report")
    for days in (1,7,30):
        page.action("report-"+str(days),str(days)+"일 요약",f"모든 프로젝트의 최근 {days}일 요약을 이 Mac에 저장합니다.",
                    lambda n=days:report(n))
    if ROOT.is_dir():
        page.action("folder","결과 폴더 열기",str(ROOT),lambda:w.run("/usr/bin/open",ROOT))
    latest = {}
    shown = excluded = 0
    for record in sorted(ROOT.glob("*.summary"),reverse=True):
        item = read_entry(record)
        if item is None:
            excluded+=1
            continue
        tool = item["tool"]
        detail = history_detail(item)
        findings = tool in FOLLOW_UP and item["count"]>0
        if len(item["project"])==12:
            newer = latest.setdefault((item["project"],tool),item)
            if newer is not item and (findings or item["reasons"]):
                follow = "경고 있음" if newer["reasons"] else "경고 없음"
                if tool in FOLLOW_UP:
                    follow += f" · 탐지 {newer['count']}건"
                detail += f"\n이후 같은 경로의 최근 검사({newer['date']}) · {follow} · 해결 여부는 별도 확인하세요."
        page.row(TOOLS[tool],detail)
        page.rows[-1].update(kind="history",warning=bool(item["reasons"]),findings=findings)
        shown+=1
        if shown==5:
            break
    if excluded:
        page.row("최근 검사 기록",exclusion_notice(excluded))
        page.rows[-1].update(kind="history",status="일부 기록 미확인",warning=True)


if __name__=="__main__":
    print(report(7))
