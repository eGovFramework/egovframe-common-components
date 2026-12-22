"""Single-organization control service. Loopback only, no remote commands."""
import hashlib
from http.client import HTTPConnection, HTTPException
from http.server import BaseHTTPRequestHandler,HTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import sys

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import baseline
import ops
import runtime
from workbench import require

ROOT = ops.ROOT/"control"
CREDENTIAL = ops.HOME/".config/maru/control.token"
PORT = 18769
ROLES = {"author":{"propose","rollback"},"reviewer":{"approve","reject"},"device":{"report"},"auditor":set()}
NAMES = baseline.PACKAGES|set(runtime.TOOLS)


def database():
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    db = sqlite3.connect(ROOT/"control.sqlite3")
    db.executescript("""
    CREATE TABLE IF NOT EXISTS users(name TEXT PRIMARY KEY,role TEXT,hash TEXT UNIQUE);
    CREATE TABLE IF NOT EXISTS policies(id INTEGER PRIMARY KEY,author TEXT,body TEXT,state TEXT,base INTEGER);
    CREATE TABLE IF NOT EXISTS devices(name TEXT PRIMARY KEY,version INTEGER,missing TEXT,seen TEXT);
    CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY,actor TEXT,action TEXT,ref INTEGER,at TEXT DEFAULT CURRENT_TIMESTAMP);
    """)
    db.row_factory=sqlite3.Row
    return db


def audit(db,actor,action,ref=0):
    db.execute("INSERT INTO audit(actor,action,ref) VALUES(?,?,?)",(actor,action,ref))


def digest(secret):
    return hashlib.sha256(secret.encode()).hexdigest()


def enroll(db,name,role):
    require(role in ROLES and re.fullmatch("[a-z][a-z0-9-]{0,39}",name),"계정 이름 또는 역할 확인 필요")
    secret = secrets.token_urlsafe(32)
    with db:
        require(not db.execute("SELECT 1 FROM users WHERE name=?",(name,)).fetchone(),"기존 계정 보호")
        db.execute("INSERT INTO users VALUES(?,?,?)",(name,role,digest(secret)))
        audit(db,name,"enroll-"+role)
    return secret


def validate(policy):
    require(isinstance(policy,dict) and set(policy)=={"profile","required","organization","checks"},"정책 필드 오류")
    require(policy["profile"] in ops.PROFILES and re.fullmatch(r"[가-힣A-Za-z0-9 ._-]{1,50}",policy["organization"]),"기관명 및 프로필 확인 필요")
    names = baseline.validate(policy["required"],NAMES)
    require(names,"필수 도구를 지정하세요.")
    checks = policy["checks"]
    require(isinstance(checks,list) and len(checks)<=20,"확장 수 확인 필요")
    for rule in checks:
        require(set(rule)=={"label","all"} and re.fullmatch(r"[가-힣A-Za-z0-9 ._-]{1,40}",rule["label"])
                and baseline.validate(rule["all"],names),"선언형 점검 규격 확인 필요")
    return policy


def handle(db,secret,action,payload):
    with db:
        db.execute("BEGIN IMMEDIATE")
        user = db.execute("SELECT * FROM users WHERE hash=?",(digest(secret),)).fetchone()
        require(user,"인증 실패")
        actor,role = user["name"],user["role"]
        current = db.execute("SELECT id,body FROM policies WHERE state='active'").fetchone()
        version = current["id"] if current else 0
        policy = json.loads(current["body"]) if current else None
        if action=="status":
            result = dict(role=role,version=version,policy=policy)
            if role!="device":
                result.update(devices=[dict(r) for r in db.execute("SELECT * FROM devices ORDER BY seen DESC LIMIT 100")],
                              audit=[dict(r) for r in db.execute("SELECT * FROM audit ORDER BY id DESC LIMIT 50")],
                              proposals=[dict(r) for r in db.execute("SELECT * FROM policies ORDER BY id DESC LIMIT 30")])
            return result
        require(action in ROLES[role],"허용되지 않은 역할")
        if action in ("propose","rollback"):
            if action=="rollback":
                row = db.execute("SELECT body FROM policies WHERE id=? AND state='retired'",(payload["id"],)).fetchone()
                require(row,"이전 정책 확인 필요")
                payload = json.loads(row["body"])
            body = json.dumps(validate(payload),ensure_ascii=False,sort_keys=True)
            ident = db.execute("INSERT INTO policies(author,body,state,base) VALUES(?,?,'pending',?)",
                               (actor,body,version)).lastrowid
        elif action in ("approve","reject"):
            ident = payload["id"]
            row = db.execute("SELECT * FROM policies WHERE id=? AND state='pending'",(ident,)).fetchone()
            require(row and row["author"]!=actor,"다른 검토자와 대기 중인 정책이 필요합니다.")
            if action=="approve":
                require(row["base"]==version,"기준 정책 변경 · 재제안 필요")
                db.execute("UPDATE policies SET state='retired' WHERE state='active'")
            db.execute("UPDATE policies SET state=? WHERE id=?",("active" if action=="approve" else "rejected",ident))
        elif action=="report":
            require(version and payload["version"]==version,"최신 정책으로 다시 점검하세요.")
            missing = baseline.validate(payload["missing"],policy["required"])
            db.execute("INSERT OR REPLACE INTO devices VALUES(?,?,?,CURRENT_TIMESTAMP)",(actor,version,json.dumps(missing)))
            ident = version
        audit(db,actor,action,ident)
        return dict(version=ident,action=action)


class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def do_POST(self):
        self.connection.settimeout(5)
        try:
            size = int(self.headers.get("Content-Length","0"))
            require(0<size<=32768 and not self.headers.get("Transfer-Encoding") and
                    self.headers.get_content_type()=="application/json" and not self.headers.get("Origin"),"형식 오류")
            token = self.headers.get("Authorization","")
            require(token.startswith("Bearer "),"인증 필요")
            action = self.path.removeprefix("/v1/")
            data = handle(self.server.db,token[7:],action,json.loads(self.rfile.read(size)))
            code = 200
        except (KeyError,TypeError,ValueError,sqlite3.Error,RecursionError,AttributeError):
            code,data = 403,dict(error="인증, 역할, 정책 또는 요청 형식 확인 필요")
        body = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type","application/json")
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Length",str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def call(action,data=None):
    require(CREDENTIAL.is_file() and not CREDENTIAL.is_symlink() and CREDENTIAL.stat().st_mode&0o077==0
            and CREDENTIAL.stat().st_uid==os.getuid(),"개인 토큰 파일과 0600 권한을 확인하세요.")
    secret = runtime.read(CREDENTIAL).strip()
    require(re.fullmatch("[a-zA-Z0-9_-]{43}",secret),"등록 토큰 확인 필요")
    client = HTTPConnection("127.0.0.1",PORT,timeout=5)
    try:
        client.request("POST","/v1/"+action,json.dumps(data or {}).encode(),
                       {"Authorization":"Bearer "+secret,"Content-Type":"application/json"})
        response = client.getresponse()
        require(response.status==200,"인증, 역할 및 정책 버전을 확인하세요.")
        return json.loads(response.read(1024*1024))
    except (HTTPException,OSError):
        raise ValueError("서버 또는 승인된 SSH 터널을 확인하세요.")
    finally:
        client.close()


def check(state):
    policy = validate(state["policy"])
    report = baseline.report(policy["profile"])
    ready = {item["id"] for item in report["rows"] if item["state"]=="ready"}
    return dict(version=state["version"],missing=sorted(set(policy["required"])-ready))


def propose(profile):
    data = baseline.report(profile)
    return dict(profile=profile,organization="MARU",required=[r["id"] for r in data["rows"] if r["required"]],checks=[])


def panel(page):
    page.row("조직 관리 서버","루프백 전용 · 등록 사용자 및 장치만 접근 가능")
    if not CREDENTIAL.is_file():
        page.row("등록 필요","관리자에게 개별 토큰을 받아 ~/.config/maru/control.token에 저장하세요.")
        return
    state = call("status")
    role = state["role"]
    policy = state["policy"]
    page.row("역할 · "+role,"활성 정책 "+str(state["version"]))
    def add(action,label,body,description):
        def execute():
            response = call(action,body)
            return "처리 완료 · "+str(response["version"])
        page.action(action,label,description,execute,[state["version"],body])
    if policy:
        page.row(policy["organization"],policy["profile"]+" · "+", ".join(policy["required"]))
        result = check(state)
        page.row("이 Mac의 확인 필요 항목",", ".join(result["missing"]) or "없음")
        if role=="device":
            add("report","결과 제출",result,"정책 번호와 미확인 도구 이름을 등록 서버로 보냅니다.")
        for rule in policy["checks"]:
            page.row(rule["label"],"확인 필요" if set(rule["all"])&set(result["missing"]) else "확인")
    if role=="author":
        page.row("정책 관리","프로필 이름을 입력해 제안하거나 이전 정책 번호를 입력해 복원을 제안하세요.")
        body = propose(page.name) if page.request=="propose" else {}
        add("propose","새 정책",body,json.dumps(body,ensure_ascii=False))
        add("rollback","복원 제안",{"id":page.name},"복원 제안 · "+page.name)
    proposals = state.get("proposals",[])
    if role=="reviewer":
        page.row("검토","대기 중인 제안 번호를 입력하세요.")
        for key,label in (("approve","승인"),("reject","반려")):
            match = next((p for p in proposals if str(p["id"])==page.name and p["state"]=="pending"),None)
            if page.request==key:
                require(match,"대기 중인 번호를 확인하세요.")
            add(key,label,{"id":page.name},label+" · "+str(match))
    for row in proposals:
        page.row(f"정책 {row['id']} · {row['state']}",row["author"]+" · "+row["body"])
    for row in state.get("devices",[]):
        page.row(row["name"],"정책 "+str(row["version"])+" · 누락 "+row["missing"]+" · "+row["seen"]+" UTC")
    for row in state.get("audit",[])[:10]:
        page.row(row["actor"]+" · "+row["action"],row["at"]+" UTC · "+str(row["ref"]))


def cli(args):
    if args==["serve"]:
        with HTTPServer(("127.0.0.1",PORT),Handler) as server:
            server.db = database()
            server.serve_forever()
    elif len(args)==3 and args[0]=="enroll":
        require(re.fullmatch("[a-z][a-z0-9-]{0,39}",args[1]),"계정 이름 확인 필요")
        db = database()
        path = ROOT/(args[1]+".token")
        with path.open("x") as out:
            out.write(enroll(db,args[1],args[2]))
        print(path)
    elif len(args)==2 and args[0]=="revoke":
        db = database()
        with db:
            require(db.execute("UPDATE users SET hash=NULL WHERE name=?",(args[1],)).rowcount,"계정 미등록")
            audit(db,args[1],"revoke")
    elif args==["status"]:
        print(json.dumps(call("status"),ensure_ascii=False))
    elif len(args)==2 and args[0]=="propose":
        print(json.dumps(call("propose",validate(json.loads(runtime.read(Path(args[1])))))))
    else:
        raise ValueError("maru control serve | enroll NAME ROLE | revoke NAME | status | propose FILE")


if __name__=="__main__":
    try:
        cli(sys.argv[1:])
    except (ValueError,OSError,TypeError,KeyError,sqlite3.Error) as error:
        sys.exit(str(error))
