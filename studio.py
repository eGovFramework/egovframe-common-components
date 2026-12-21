"""Optional development services. Inspection never launches project code."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import ops
import runtime
import workbench as w
from workbench import require

ROOT = ops.ROOT / "studio"
OPT = w.BREW.parent.parent / "opt"
PACKAGES = {"java": {"tomcat@9":"Tomcat 9", "tomcat@10":"Tomcat 10",
                     "gradle@8":"Gradle 8", "gradle":"Gradle"}}


def policy():
    file = w.BASE/"maru-studio-v1.json"
    try:
        src = w.repo("chezmoi-dotfiles")/"docs"/file.name
    except ValueError:
        pass
    else:
        if src.exists():
            file = src
    data = json.loads(runtime.read(file))
    require(data["version"]==1,"dotfiles 정책을 확인하세요.")
    for page, allowed in PACKAGES.items():
        names = data.get(page,[])
        require(isinstance(names,list) and len(names)==len(set(names)) and set(names)<=set(allowed),
                "허용된 패키지 목록을 확인하세요.")
    return data


class Page:
    def __init__(self, key, folder=None, name=""):
        self.key, self.folder, self.name = key, folder, name
        self.rows, self.actions = [], {}

    def row(self, title, detail):
        self.rows.append(dict(title=title,detail=detail,buttons=[]))

    def action(self, key, label, description, perform, state=None):
        require(key not in self.actions,"작업 식별자 중복")
        self.rows[-1]["buttons"].append(dict(id=key,label=label))
        token = ops.digest([self.key,str(self.folder),self.name,key,description,state])
        self.actions[key] = (dict(message=description,token=token),perform)

    def execute(self, key, token=None):
        require(key in self.actions,"현재 사용할 수 없는 작업입니다. 새로고침하세요.")
        preview, perform = self.actions[key]
        if token is None:
            return preview
        require(token==preview["token"],"상태 변경 감지 · 다시 확인하세요.")
        return dict(message=perform() or "완료")


def brew(*args):
    env = dict(os.environ,HOMEBREW_NO_AUTO_UPDATE="1",HOMEBREW_NO_INSTALL_CLEANUP="1",
               HOMEBREW_NO_AUTOREMOVE="1")
    return w.run(w.BREW,*args,env=env)


def keg(name):
    path = OPT/name
    if path.is_dir() and path.resolve().parent==w.CELLAR/name:
        return str(path.resolve())
    return ""


def package(name, remove=False):
    record = ROOT/(name+".json")
    if remove:
        require(keg(name) and runtime.read(record)==keg(name),"외부 설치 보호")
        brew("uninstall","--formula",name)
        record.unlink()
        return name+" 제거 완료"
    require(not (w.CELLAR/name).exists() and not (OPT/name).exists(),"기존 설치 보호")
    brew("install","--formula",name)
    require(keg(name),"설치 경로를 확인하세요.")
    runtime.write(record,keg(name))
    return name+" 설치 완료"


def formula(page,name,extra="",allow_remove=True):
    installed = keg(name)
    owned = bool(installed and runtime.read(ROOT/(name+".json"))==installed)
    external = (w.CELLAR/name).exists() or (OPT/name).exists()
    status = ("MARU 관리" if owned else "외부 관리") if external else "미설치"
    detail = " · ".join(filter(None,[status,Path(installed).name,extra]))
    page.row(PACKAGES[page.key][name],detail)
    if not external and w.BREW.is_file():
        page.action("install-"+name,"설치",f"Homebrew로 {name} 및 의존성을 설치합니다. 서버는 시작하지 않습니다.",
                    lambda:package(name))
    if owned and allow_remove:
        page.action("remove-"+name,"제거",f"{installed} 패키지를 제거합니다. 데이터는 유지합니다.",
                    lambda:package(name,True),installed)


def java(page):
    folder = page.folder
    if folder:
        pom = runtime.read(folder/"pom.xml")
        gradle = "\n".join(runtime.read(folder/f) for f in ("build.gradle","build.gradle.kts"))
        for label,pattern in (
            ("전자정부 표준프레임워크",r"(?i)(?:org\.egovframe|egovframework|egovframe\.rte)"),
            ("Spring Boot",r"org\.springframework\.boot|spring-boot-starter"),
            ("Servlet API",r"(?:javax|jakarta)\.servlet")):
            found = re.search(pattern,pom+"\n"+gradle)
            if found:
                page.row(label,found[0])
        for tag,value in re.findall(r"<([\w.-]*(?:egov|spring-boot)[\w.-]*version|packaging)>([\w.+-]+)<",pom,re.I)[:8]:
            page.row(tag,value)
        parent = re.search(r"<parent>(.*?)</parent>",pom,re.S)
        if parent and "spring-boot-starter-parent" in parent[1]:
            version = re.search(r"<version>([\w.+-]+)</version>",parent[1])
            if version:
                page.row("Spring Boot Parent",version[1])
        try:
            active = runtime.current()
        except ValueError:
            active = {}
        for note in runtime.inspect(folder,active):
            page.row("프로젝트 선언",note)
        if not pom and not gradle:
            page.row("빌드 파일","선택한 폴더에 Maven 또는 Gradle 선언이 없습니다.")
    page.row("빌드 도구 선택","프로젝트의 mvnw·gradlew를 우선 확인하세요. JDK와 Maven은 개발 런타임에서 관리합니다.")
    page.row("Spring Initializr","새 프로젝트의 의존성과 버전을 선택합니다.")
    page.action("spring","열기","브라우저에서 start.spring.io를 엽니다. 프로젝트 정보는 보내지 않습니다.",
                lambda:w.run("/usr/bin/open","https://start.spring.io/"))
    for name in policy().get("java",[]):
        formula(page,name)


PAGES = {"java":java}


def main(args):
    parser = argparse.ArgumentParser()
    parser.add_argument("page",choices=PAGES)
    parser.add_argument("verb",choices=["status","plan","apply"],nargs="?",default="status")
    parser.add_argument("params",nargs="*")
    parser.add_argument("--folder",type=Path)
    parser.add_argument("--name",default="")
    a = parser.parse_args(args)
    require(len(a.params)=={"status":0,"plan":1,"apply":2}[a.verb],"인수 확인 필요")
    folder = a.folder.expanduser().resolve(strict=True) if a.folder else None
    require(not folder or (folder.is_dir() and folder!=w.HOME and folder.parent!=folder),"프로젝트 폴더 확인 필요")
    page = Page(a.page,folder,a.name)
    if a.verb=="status":
        PAGES[a.page](page)
        return dict(rows=page.rows)
    w.STATE.mkdir(parents=True,exist_ok=True)
    ROOT.mkdir(parents=True,exist_ok=True)
    with (w.STATE/".lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        PAGES[a.page](page)
        return page.execute(*a.params)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (ValueError,OSError,TypeError,KeyError,IndexError,subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
