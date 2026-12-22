"""Generate project-local Maven configuration and inspect offline transfer sets."""
import hashlib
import json
from pathlib import Path
import re
import stat
from urllib.parse import urlsplit
from xml.sax.saxutils import escape
import ops
import portfolio
import runtime
import workbench as w
from workbench import require

DEST = ops.ROOT/"transfer"


def rules():
    src = w.BASE/"maru-delivery-v1.json"
    try:
        p = w.repo("chezmoi-dotfiles")/"docs"/src.name
        if p.exists():
            src = p
    except ValueError:
        pass
    config = json.loads(runtime.read(src))
    require(config["version"]==1 and config["java"]=="17" and type(config["offline"]) is bool
            and all(re.fullmatch(r"\d+\.\d+\.\d+",config[key]) for key in ("spring","egov")),"버전 규격 확인 필요")
    require(set(config["mirrors"])<={"maven","npm","python"},"미러 확인 필요")
    for url in config["mirrors"].values():
        u = urlsplit(url)
        require(u.scheme=="https" and u.hostname and not (u.username or u.password or u.query or u.fragment)
                and all(32<ord(c)<127 for c in url),"인증 정보 없는 HTTPS 미러 주소가 필요합니다.")
    return config


def scaffold(name,egov,config):
    require(re.fullmatch("[a-z][a-z0-9-]{0,49}",name),"영문 소문자로 시작하는 프로젝트 이름을 입력하세요.")
    catalog = runtime.catalog()
    jdk = catalog["java@"+config["java"]]["version"]
    mvn = next(v["version"] for v in catalog.values() if v["name"]=="maven" and v["default"])
    if egov:
        group,artifact,version = "org.egovframe.boot","egovframe-boot-starter-parent",config["egov"]
    else:
        group,artifact,version = "org.springframework.boot","spring-boot-starter-parent",config["spring"]
    repo = '<repositories><repository><id>egovframe2</id><url>https://maven.egovframe.go.kr/maven/</url></repository></repositories>' if egov else ""
    dep = '<dependency><groupId>org.egovframe.rte</groupId><artifactId>egovframe-rte-ptl-mvc</artifactId></dependency>' if egov else ""
    pom = f"""<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent><groupId>{group}</groupId><artifactId>{artifact}</artifactId><version>{version}</version><relativePath/></parent>
  <groupId>local.maru</groupId><artifactId>{name}</artifactId><version>0.1.0</version>
  <properties><java.version>17</java.version></properties>
  {repo}
  <dependencies>
    <dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-web</artifactId></dependency>
    {dep}
    <dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-test</artifactId><scope>test</scope></dependency>
  </dependencies>
  <build><plugins><plugin><groupId>org.springframework.boot</groupId><artifactId>spring-boot-maven-plugin</artifactId></plugin></plugins></build>
</project>
"""
    mirrors = config["mirrors"]
    mirror = ""
    if "maven" in mirrors:
        mirror = "<mirrors><mirror><id>internal</id><mirrorOf>*</mirrorOf><url>"+escape(mirrors["maven"])+"</url></mirror></mirrors>"
    files = {"pom.xml":pom,"mise.toml":f'[tools]\njava = "{jdk}"\nmaven = "{mvn}"\n',
             ".gitignore":"target/\n.env*\n*.key\n*.pem\n.mise.local.toml\n",
             ".mvn/settings.xml":"<settings>"+mirror+"</settings>\n",
             ".mvn/maven.config":"--settings\n.mvn/settings.xml\n"+("--offline\n" if config["offline"] else ""),
             "README.md":f"# {name}\n\nJava 17 · {artifact} {version}\n\n루트에서 mvn test 후 mvn spring-boot:run을 실행합니다. 오프라인은 사전 캐시가 필요합니다.\n",
             "src/main/resources/application.properties":"server.address=127.0.0.1\n",
             "src/main/java/local/maru/Application.java":"""package local.maru;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.web.bind.annotation.*;
@SpringBootApplication
@RestController
public class Application {
    public static void main(String[] args) { SpringApplication.run(Application.class,args); }
    @GetMapping("/health") public String health() { return "ok"; }
}
""",
             "src/test/java/local/maru/ApplicationTest.java":"""package local.maru;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.assertEquals;
class ApplicationTest {
    @Test void health() { assertEquals("ok",new Application().health()); }
}
"""}
    if "npm" in mirrors:
        files[".npmrc"]="registry="+mirrors["npm"]+"\n"
    if "python" in mirrors:
        files["pip.conf"]="[global]\nindex-url = "+mirrors["python"]+"\n"
    return files


def manifest(folder):
    entries = {}
    for file in folder.rglob("*"):
        require(not file.is_symlink(),"링크는 반입 대상에서 제외하세요.")
        if file.is_dir():
            continue
        rel = str(file.relative_to(folder))
        require(file.is_file() and re.fullmatch(r"[a-zA-Z0-9_@+./-]+",rel) and len(entries)<10000
                and file.suffix.lower() in (".jar",".pom",".whl",".tgz",".zip",".pkg",".gz",".module",".xml"),
                "패키지와 의존성 파일만 별도 폴더에 모으세요.")
        digest = hashlib.sha256()
        with file.open("rb") as src:
            for chunk in iter(lambda:src.read(1024*1024),b""):
                digest.update(chunk)
        entries[rel] = digest.hexdigest()
    require(entries,"반입 대상이 없습니다.")
    return json.dumps(entries,sort_keys=True,indent=2)+"\n"


def transfer(folder,expected):
    body = manifest(folder)
    checksum = hashlib.sha256(body.encode()).hexdigest()
    if expected is not None:
        require(expected==checksum,"승인된 파일 목록과 다릅니다.")
        return "반입 목록 일치 · "+str(len(json.loads(body)))+"개"
    path = DEST/(checksum+".json")
    runtime.write(path,body)
    return str(path)+"\nSHA-256 "+checksum


def approved(config,group):
    require(group in ("public","si"),"반입 영역 확인 필요")
    policies = config.get("approvedManifests",{})
    require(isinstance(policies,dict),"반입 정책 형식 확인 필요")
    hashes = policies.get(group,[])
    require(isinstance(hashes,list) and all(isinstance(x,str) and re.fullmatch("[0-9a-f]{64}",x) for x in hashes),
            "승인 목록 해시 형식 확인 필요")
    return hashes


def verify_policy(folder,config,group):
    accepted = approved(config,group)
    require(accepted,"승인된 목록이 없습니다. dotfiles 반입 정책을 확인하세요.")
    body = manifest(folder)
    digest = hashlib.sha256(body.encode()).hexdigest()
    require(digest in accepted,"해당 영역의 승인 목록과 다릅니다.")
    result = dict(group=group,sha256=digest,count=len(json.loads(body)),checked=ops.stamp())
    report = DEST/("verification-"+result["checked"]+".json")
    runtime.write(report,json.dumps(result,indent=2))
    return group+" 정책 일치 · "+str(result["count"])+"개 · "+str(report)


def panel(page):
    import studio
    config = rules()
    page.row("반입 환경","Maven 오프라인" if config["offline"] else "Maven 온라인 · 승인 미러 확인 필요")
    base = portfolio.project_root()
    for group in ("public","si"):
        root = base/group
        page.row(studio.GROUPS[group]+" · Java 17",str(root))
        for kind in ("egov","spring"):
            key = group+"-"+kind
            label = ("eGovFrame " if kind=="egov" else "Spring Boot ")+config[kind]
            if page.request==key:
                files = scaffold(page.name,kind=="egov",config)
                dest = root/page.name
                require(not dest.exists() and dest.resolve()==dest,"기존 프로젝트 또는 링크 보호")
                page.action(key,label,label+" · "+str(dest)+"\n"+files["mise.toml"],
                            lambda d=dest,f=files:studio.create_project(d,f),files)
            else:
                page.action(key,label,label,lambda:None)
    if page.folder:
        if (page.folder/".project").exists():
            page.row("Eclipse 프로젝트","원본 유지 · Maven 전환 전 classpath와 서버 설정 확인")
        try:
            notes = runtime.inspect(page.folder,runtime.current())
        except (OSError,ValueError,KeyError,TypeError):
            notes = ["런타임 조회 불가 · 파일 목록 검증은 계속할 수 있습니다."]
        for note in notes:
            page.row("호환성 검토",note)
        page.row("반입 파일 목록","파일별 SHA-256 목록 생성 또는 별도 경로로 전달받은 목록 해시와 대조합니다.")
        page.action("manifest","목록 생성",str(page.folder)+" 하위 파일을 해시합니다.",lambda:transfer(page.folder,None))
        page.action("verify","해시 비교","입력한 목록 해시와 현재 파일을 비교합니다.",lambda:transfer(page.folder,page.name))

        for group in ("public","si"):
            hashes = approved(config,group)
            label = studio.GROUPS[group]
            page.row(label+" 반입 정책",f"등록 목록 {len(hashes)}개 · 단순 해시 비교와 별도입니다.")
            if hashes:
                page.action("verify-"+group,label+" 정책 대조",label+" 승인 목록과 대조하고 경로를 제외한 결과를 저장합니다.",
                            lambda g=group:verify_policy(page.folder,config,g),hashes)
