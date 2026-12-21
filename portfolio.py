"""Local inventory. Only direct children of approved workspace roots are inspected."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess
import runtime
import workbench as w

MARKERS = {"pom.xml":"Maven","build.gradle":"Gradle","build.gradle.kts":"Gradle",
           "package.json":"Node","pyproject.toml":"Python","Package.swift":"Swift",
           "go.mod":"Go","Cargo.toml":"Rust","Dockerfile":"Docker",
           "compose.yaml":"Compose","docker-compose.yml":"Compose"}
GROUPS = {"personal":"개인","si":"SI","public":"공공기관"}


def roots(groups):
    for group in groups:
        w.require(group in GROUPS,"프로젝트 경로 확인 필요")
        base = w.HOME/"Developer"/group
        if base.resolve()==base and base.is_dir():
            yield group,base


def candidates(groups):
    for group,base in roots(groups):
        for folder in sorted(base.iterdir(),key=lambda p:p.name.casefold()):
            if folder.name.startswith(".") or folder.is_symlink() or not folder.is_dir():
                continue
            dotgit = folder/".git"
            if dotgit.is_symlink():
                continue
            if dotgit.exists() or any((folder/key).is_file() for key in MARKERS):
                yield group,folder


def branch(folder):
    git = folder/".git"
    if not git.is_dir() or git.is_symlink():
        return "워크트리" if git.is_file() else "Git 미확인"
    head = runtime.read(git/"HEAD").strip()
    if re.fullmatch("[0-9a-f]{40,64}",head):
        return "분리된 HEAD "+head[:8]
    if not head.startswith("ref: refs/heads/"):
        return "브랜치 미확인"
    local = head[16:]
    if not re.fullmatch("[a-zA-Z0-9._/-]{1,150}",local):
        return local[:150]
    # Local refs only. No checkout, status filters, hooks or credential prompts.
    cmd = ["/usr/bin/git","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
           "-C",str(folder),"for-each-ref","--format=%(upstream:track,nobracket)",head[5:]]
    try:
        proc = subprocess.run(cmd,capture_output=True,text=True,timeout=3,stdin=subprocess.DEVNULL,
                              env=dict(HOME=str(w.HOME),PATH="/usr/bin:/bin",GIT_OPTIONAL_LOCKS="0",
                                       GIT_NO_LAZY_FETCH="1",GIT_ALLOW_PROTOCOL="",LC_ALL="C"))
        if proc.returncode:
            return local+" · 비교 불가"
        difference = proc.stdout.strip().replace("ahead ","앞섬 ").replace("behind ","뒤처짐 ").replace("gone","추적 브랜치 없음")
        return local+(" · "+difference if difference else "")
    except (OSError,subprocess.TimeoutExpired):
        return local+" · 비교 불가"


def describe(pair,active):
    group,folder = pair
    item = dict(id=group+"/"+folder.name,group=group,name=folder.name,path=str(folder),
                stack=[],branch="",notes=[],attention=False)
    try:
        item["branch"] = branch(folder)
        stack = {value for key,value in MARKERS.items() if (folder/key).is_file()}
        if next(folder.glob("*.swift"),None):
            stack.add("Swift")
        if (folder/"Brewfile").is_file():
            stack.add("Homebrew")
        manifest = runtime.read(folder/"pom.xml")
        if "egov" in manifest.lower():
            stack.add("eGovFrame")
        if "spring-boot" in manifest:
            stack.add("Spring Boot")
        item["notes"] = runtime.inspect(folder,active)
        for entry in item["notes"]:
            for word,label in (("node","Node"),("python","Python"),("java","Java")):
                if word in entry.lower():
                    stack.add(label)
        item["stack"] = sorted(stack)
        item["attention"] = any("홈과 다름" in s or "홈 미설치" in s or "형식 확인" in s for s in item["notes"])
    except (OSError,ValueError):
        item.update(attention=True,notes=["파일 접근 확인 필요"])
    return item


def inventory(groups):
    try:
        active = runtime.current()
    except (ValueError,OSError):
        active = {}
    folders = list(candidates(groups))
    with ThreadPoolExecutor(max_workers=4) as pool:
        projects = list(pool.map(lambda p:describe(p,active),folders))
    return dict(projects=projects,active=active)
