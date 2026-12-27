import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler,HTTPServer
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
import ax_fleet as f


class Fleet(unittest.TestCase):
    def test_project_and_offline(self):
        cfg = f.validate(dict(devices=[dict(role="brain",id="mini",host="mini",path="/x/latest.json")],
                              brain="mini",model="base",offline=True,projectModels={"personal/app":"special"}))
        self.assertEqual(f.selected_config(cfg,f.w.HOME/"Developer/personal/app")["model"],"special")
        self.assertEqual(f.selected_config(cfg,f.w.HOME/"Developer/si/app")["model"],"base")
        with patch.object(f,"token") as token, self.assertRaises(ValueError):
            f.infer(cfg,"private")
        token.assert_not_called()
        with self.assertRaises(ValueError):
            f.validate(dict(cfg,projectModels={"public/app":"no"}))

    def test_loopback(self):
        seen = []
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*args):
                pass
            def do_GET(self):
                seen.append(self.path)
                self.send_response(200 if self.headers["Authorization"]=="Bearer sample" else 401)
                self.end_headers()
                self.wfile.write(json.dumps({"data":[{"id":"local/qwen"}]}).encode())
            def do_POST(self):
                seen.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"choices":[{"message":{"content":"ok"}}]}')
        with HTTPServer(("127.0.0.1",0),Handler) as server,tempfile.TemporaryDirectory() as tmp,patch.object(f,"PORT",server.server_port),patch.object(f,"CACHE",Path(tmp)),patch.object(f,"token",return_value="sample"),patch.object(f.network,"read_profile",return_value=("personal",{"valid":True})):
            threading.Thread(target=server.serve_forever,daemon=True).start()
            try:
                dev = dict(role="brain",id="mini")
                cfg = f.validate(dict(devices=[dev],model="local/qwen",brain="mini"))
                f.cached(dev).write_text(json.dumps(dict(role="brain",ts=datetime.now(timezone.utc).isoformat(),counts={"OK":1},overall="OK")))
                self.assertEqual(f.infer(cfg,"hello"),"ok")
                self.assertEqual(seen[-1]["brain_fact_check"],"off")
                self.assertIn("사용 가능 · local/qwen",f.infer(cfg))
                cfg["model"]="other"
                with self.assertRaises(ValueError):
                    f.infer(cfg,"private")
                self.assertEqual(len(seen),6)
                result,seconds = f.infer(dict(cfg,model='local/qwen'),'measure',benchmark=True)
                self.assertGreater(seconds,0)
                self.assertEqual(result['choices'][0]['message']['content'],'ok')
                self.assertEqual(seen[-1]['max_tokens'],64)
            finally:
                server.shutdown()

    def test_tunnel_discards_other_model_for_chat_and_benchmark(self):
        device = dict(role='brain',id='mini')
        cfg = dict(devices=[device],model='demo',brain='mini')
        reply = dict(model='other',choices=[dict(message=dict(content='answer'))])
        with patch.object(f.network,'read_profile',return_value=('personal',{'valid':True})), \
             patch.object(f.runtime,'read',return_value='{}'),patch.object(f,'state',return_value=dict(status='OK')), \
             patch.object(f,'token',return_value='sample'),patch.object(f,'request') as request:
            for benchmark in (False,True):
                request.side_effect = [dict(data=[dict(id='demo')]),{},reply]
                with self.assertRaisesRegex(ValueError,'모델'):
                    f.infer(cfg,'question',benchmark=benchmark)

    def test_reject(self):
        with self.assertRaises(ValueError):
            f.validate(dict(devices=[dict(id="mini",role="brain",host="-o",path="/x/latest.json")]))
        with patch.object(f.network,"read_profile",return_value=("public",{})),self.assertRaises(ValueError):
            f.infer({},"private")


class Agents(unittest.TestCase):
    def test_flow(self):
        import ax_agents as a
        import studio
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)/"tasks"):
            root = Path(tmp).resolve()/"repo"
            root.mkdir()
            a.git(root,"init","-b","main")
            page = studio.Page("agents",root)
            a.panel(page)
            self.assertNotIn("start",page.actions)
            self.assertIn("첫 커밋",page.rows[-1]["detail"])
            page = studio.Page("agents",root,"demo")
            page.request = "start"
            with self.assertRaisesRegex(ValueError,"첫 커밋"):
                a.panel(page)
            self.assertFalse(a.ROOT.exists())
            a.git(root,"-c","user.name=Test","-c","user.email=test@example.org","commit","--allow-empty","-m","init")
            a.panel(page)
            plan = page.execute("start")
            work = Path(page.execute("start",plan["token"])["message"])
            base = work.parent
            record = json.loads((base/"task.json").read_text())
            for i in range(3):
                a.run_job(base,record,["/usr/bin/false"],"test")
            self.assertEqual(record["status"],"중지")
            a.transition(base,record,"resume")
            a.run_job(base,record,["/usr/bin/true"],"test")
            for role in a.ROLES:
                a.transition(base,record,"advance")
            (work/"new").touch()
            with self.assertRaises(ValueError):
                a.merge(root,base,record,record["tested"])
            (work/"new").unlink()
            a.merge(root,base,record,record["tested"])
            self.assertTrue(Path(a.archive(base,record)).exists())


class Delivery(unittest.TestCase):
    def test_templates(self):
        import ax_delivery as d
        import xml.etree.ElementTree as xml
        cfg = dict(java="17",egov="5.1.0",spring="3.5.7",mirrors={"maven":"https://internal/maven"},offline=True)
        tools = {"java@17":dict(name="java",version="17"),"maven":dict(name="maven",default=True,version="3.9")}
        with patch.object(d.runtime,"catalog",return_value=tools):
            for egov in (True,False):
                files = d.scaffold("demo",egov,cfg)
                xml.fromstring(files["pom.xml"])
                xml.fromstring(files[".mvn/settings.xml"])
                self.assertIn("--offline",files[".mvn/maven.config"])
                self.assertEqual(egov,"org.egovframe.boot" in files["pom.xml"])

    def test_transfer(self):
        import ax_delivery as d
        with tempfile.TemporaryDirectory() as tmp,patch.object(d,"DEST",Path(tmp)/"out"):
            source = Path(tmp)/"input"
            source.mkdir()
            file = source/"demo.jar"
            file.write_bytes(b"hello")
            digest = d.transfer(source,None).split()[-1]
            self.assertIn("일치",d.transfer(source,digest))
            config = {"approvedManifests":{"si":[digest]}}
            import studio
            page = studio.Page("delivery",source)
            page.request = "verify-si"
            with patch.object(d.runtime,"current",side_effect=ValueError("mise")),patch.object(d,"rules",return_value=dict(config,offline=True,egov="5.1.0",spring="3.5.7")):
                d.panel(page)
            self.assertIn("verify-si",page.actions)
            self.assertNotIn("verify-public",page.actions)
            plan = page.execute("verify-si")
            self.assertIn("si 정책 일치",page.execute("verify-si",plan["token"])["message"])
            with self.assertRaises(ValueError):
                d.verify_policy(source,config,"public")
            with self.assertRaises(ValueError):
                d.approved({"approvedManifests":{"public":["abc"]}},"public")
            reports = list(d.DEST.glob("verification-*.json"))
            self.assertEqual(len(reports),1)
            self.assertNotIn(str(source),reports[0].read_text())
            file.write_bytes(b"changed")
            with self.assertRaises(ValueError):
                d.verify_policy(source,config,"si")
            with self.assertRaises(ValueError):
                d.transfer(source,digest)


class Security(unittest.TestCase):
    def test_impossible_report_dates(self):
        import ax_security as a
        for args in (["preview","2024-02-30","2024-03-01"],["export","2024-02-29","2024-02-30"],
                     ["preview","20240229","2024-03-01"],["preview","2024-W09-4","2024-03-01"]):
            with self.subTest(args=args),self.assertRaisesRegex(SystemExit,"YYYY-MM-DD") as raised:
                a.command(args)
            self.assertNotIn("out of range",str(raised.exception))

    def test_damaged_summaries_do_not_hide_valid_interval_or_imply_clean_scan(self):
        import ax_security as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)),patch.object(a.antivirus,"REPORTS",Path(tmp)),patch.object(a.antivirus,"health",return_value=[]):
            day=a.date(2024,2,29)
            good=dict(tool="trivy",date=day.isoformat(),count=2,warning=True)
            a.runtime.write(a.ROOT/"prior.summary",json.dumps(dict(good,date="2024-02-28")))
            bad=[b'{',b'['*1500+b']'*1500,b'{"tool":"trivy","date":"2024-02-29","count":9,"project":"\xff"}']
            bad.extend(json.dumps(dict(good,**fields)).encode() for fields in (
                dict(date="2023-02-29"),dict(date="20240229"),dict(tool=[]),dict(count=True)))
            for i,raw in enumerate(bad):
                (a.ROOT/f"private-{i}.summary").write_bytes(raw)
            empty=a.summary_between(day,day)
            self.assertEqual(empty["totals"]["trivy"],[0,0])
            self.assertIn("기록 미확인",a.markdown(empty))
            a.runtime.write(a.ROOT/"good.summary",json.dumps(good))
            directory=Path(a.save_report(a.summary_between(day,day)))
            result=json.loads((directory/"summary.json").read_text())
            self.assertEqual(result["totals"]["trivy"],[1,2])
            self.assertEqual((result["excluded"],result["warnings"]),(len(bad),1))
            text=(directory/"summary.md").read_text()
            self.assertIn(f"{len(bad)}건을 제외",text)
            self.assertNotIn("private-",text)
            self.assertIn("trivy,1,2",(directory/"summary.csv").read_text())
            self.assertEqual([(a.ROOT/f"private-{i}.summary").read_bytes() for i in range(len(bad))],bad)

    def test_invalid_report_filename_in_valid_interval(self):
        import ax_security as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)),patch.object(a.antivirus,"REPORTS",Path(tmp)),patch.object(a.antivirus,"health",return_value=[]):
            for stamp in ("20240229","20240230","20240231"):
                (a.ROOT/(stamp+"-scan.txt")).write_text("일시\n탐지 또는 검사 한도 초과\n갱신 실패")
            scans=a.summary_between(a.date(2024,2,28),a.date(2024,3,1))["scans"]
            self.assertEqual((scans["alert"],scans["updateFailed"]),(1,1))

    def test_date_ranges_and_warnings(self):
        import ax_security as a
        today=a.date.today()
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)),patch.object(a.antivirus,"REPORTS",Path(tmp)),patch.object(a.antivirus,"health",return_value=[]):
            for age in (0,1,6,7,29,30):
                day=today-a.timedelta(days=age)
                a.runtime.write(a.ROOT/f"{age}.summary",json.dumps(dict(tool="trivy",date=day.isoformat(),count=2,warning=age==6)))
                (a.ROOT/(day.strftime("%Y%m%d")+"-sample.txt")).write_text("일시\n탐지 또는 검사 한도 초과\n갱신 실패\n비공개 경로")
            for days,expected in [(1,1),(7,3),(30,5)]:
                result=a.summary_between(today-a.timedelta(days=days-1),today)
                self.assertEqual(result["totals"]["trivy"],[expected,expected*2])
                self.assertEqual(result["scans"]["alert"],expected)
                self.assertEqual(result["scans"]["updateFailed"],expected)
                self.assertNotIn("비공개",a.markdown(result))
            old=today-a.timedelta(days=6)
            custom=a.summary_between(old,old)
            self.assertEqual(custom["warnings"],1)
            self.assertIn("경고 포함 검사 1회",a.markdown(custom))
            self.assertIn("원인 미기록",a.markdown(custom))
            self.assertIn("조치 여부 미확인",a.markdown(custom))
            for start,end in [(today,old),(today,today+a.timedelta(days=1))]:
                with self.assertRaises(ValueError):
                    a.summary_between(start,end)
    def test_health(self):
        import ax_security as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)),patch.object(a.antivirus,"health",return_value=[]):
            a.runtime.write(a.ROOT/"sample.summary",json.dumps(dict(tool="syft",date=a.date.today().isoformat(),count=7)))
            directory = Path(a.report(7))
            self.assertEqual(json.loads((directory/"summary.json").read_text())["totals"]["syft"],[1,7])
            self.assertIn("미검사",(directory/"summary.md").read_text())
            self.assertTrue((directory/"summary.csv").exists())

    def test_local_only(self):
        import ax_security as a
        self.assertIn("--offline-scan",a.TRIVY)
        self.assertIn("--skip-db-update",a.TRIVY)


class Knowledge(unittest.TestCase):
    def test_korean_credentials_are_not_handover_evidence(self):
        import ax_knowledge as a
        import unicodedata
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp).resolve()
            lines = ['REQ-610 공개']
            for form in ('NFC','NFD'):
                lines.extend(unicodedata.normalize(form,entry) for entry in
                             ('REQ-611 인증키=EXAMPLE_ALPHA','REQ-612 암호: EXAMPLE_GAMMA'))
            (folder/'README.md').write_text('\n'.join(lines))
            self.assertEqual(a.evidence(folder)['01 요구사항 정의서'],['REQ-610 · README.md:1'])
            self.assertEqual(a.retrieve(folder,'REQ'),'README.md:1 · REQ-610 공개')

    def test_export_pairs_korean_requirement_ids_with_their_actual_lines(self):
        import ax_knowledge as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)/"out"):
            folder = Path(tmp).resolve()/"demo"
            folder.mkdir()
            (folder/"README.md").write_text("REQ-101을 구현\nSFR-103은 선택\nNFR-104가 필요\nFUN-105를 포함\n"
                                            "REQ-511이다. REQ-512도 해당\nREQ-10A XREQ-11 REQ-12_ REQ-1234567")
            evidence = a.evidence(folder)
            expected = [('REQ-101',1),('SFR-103',2),('NFR-104',3),('FUN-105',4),('REQ-511',5),('REQ-512',5)]
            self.assertEqual(evidence['01 요구사항 정의서'],[f'{req} · README.md:{line}' for req,line in expected])
            self.assertEqual(evidence['02 요구사항 추적표'],
                             [f'{req} | README.md:{line} | 구현·검증 연결 검토 필요' for req,line in expected])

    def test_export_quotes_original_lines_not_generated_requirements_or_tests(self):
        import ax_knowledge as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)/"out"):
            folder = Path(tmp).resolve()/"demo"
            docs = folder/"docs"
            docs.mkdir(parents=True)
            (docs/"spec.markdown").write_text("> 설명 `예시\nREQ-801 <!-- 가짜\n> 끝` REQ-301 본문\n\nREQ-302 본문")
            (docs/"requirements.md").write_text("<!-- maru:requirements -->\n- REQ-301 복제\n<!-- /maru:requirements -->\n")
            (docs/"trace.md").write_text("<!-- maru:trace -->\n- REQ-917 시험 연결\n<!-- /maru:trace -->\nREQ-303 직접 작성\n")
            output = Path(a.export(folder))
            definitions = (output/"01 요구사항 정의서.md").read_text()
            trace = (output/"02 요구사항 추적표.md").read_text()
            search = a.retrieve(folder,"REQ")
            for text in (definitions,trace,search):
                for number,reference in [(301,"spec.markdown:3"),(302,"spec.markdown:5"),(303,"trace.md:4")]:
                    self.assertEqual(text.count(f"REQ-{number}"),1)
                    self.assertIn("docs/"+reference,text)
                self.assertNotIn("REQ-801",text)
                self.assertNotIn("REQ-917",text)
            self.assertIn("요구사항 인용 3건",(output/"10 인수인계 및 완료 보고서.md").read_text())

    def test_evidence(self):
        import ax_knowledge as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)/"out"):
            folder = Path(tmp).resolve()/"demo"
            folder.mkdir()
            (folder/"README.md").write_text("REQ-12 로그인\npassword=로그인\n")
            (folder/"App.java").write_text('@GetMapping("/api")')
            (folder/"test.sql").write_text("CREATE TABLE IF NOT EXISTS board(id int);")
            (folder/"TEST-foo.xml").write_text('<testsuite tests="2" failures="1" errors="0" skipped="0"/>')
            self.assertNotIn("password",a.retrieve(folder,"로그인"))
            self.assertIn("README.md:1",a.retrieve(folder,"로그인"))
            output = Path(a.export(folder))
            self.assertEqual(len(list(output.glob("*.md"))),10)
            data = str(a.evidence(folder))
            for value in ("/api","board","failures 1","REQ-12"):
                self.assertIn(value,data)


class Control(unittest.TestCase):
    def test_policy(self):
        import ax_control as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)):
            db = a.database()
            tokens = {r:a.enroll(db,r,r) for r in a.ROLES}
            def run(role,action,**body):
                return a.handle(db,tokens[role],action,body)
            policy = dict(profile="si",organization="테스트",required=["git"],checks=[dict(label="Git",all=["git"])])
            for _ in range(2):
                run("author","propose",**policy)
            with self.assertRaises(ValueError):
                run("author","approve",id=1)
            run("reviewer","approve",id=1)
            with self.assertRaises(ValueError):
                run("reviewer","approve",id=2)
            run("device","report",version=1,missing=["git"])
            self.assertNotIn("devices",run("device","status"))
            self.assertEqual(len(run("auditor","status")["devices"]),1)
            with self.assertRaises(ValueError):
                run("device","report",version=1,missing=["private"])
            run("author","propose",**policy)
            run("reviewer","approve",id=3)
            run("author","rollback",id=1)
            run("reviewer","approve",id=4)
            self.assertEqual(run("device","status")["version"],4)
            with self.assertRaises(ValueError):
                a.validate(dict(policy,command="hidden"))
            db.close()

    def test_service(self):
        import ax_control as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)),patch.object(a,"CREDENTIAL",Path(tmp)/"test.token"),HTTPServer(("127.0.0.1",0),a.Handler) as server,patch.object(a,"PORT",server.server_port):
            a.cli(["enroll","admin","author"])
            (Path(tmp)/"admin.token").rename(a.CREDENTIAL)
            def service():
                server.db=a.database()
                server.serve_forever()
                server.db.close()
            threading.Thread(target=service,daemon=True).start()
            try:
                self.assertEqual(a.call("status")["role"],"author")
                a.cli(["revoke","admin"])
                with self.assertRaises(ValueError):
                    a.call("status")
            finally:
                server.shutdown()


class AppRecovery(unittest.TestCase):
    def test_rollback(self):
        import ops as o
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp).resolve()
            ident="20261221-173708"
            folder=root/"backups"/ident
            old=folder/"previous.bundle"
            old.mkdir(parents=True)
            app=root/"installed.app"
            app.mkdir()
            (app/"new").touch()
            def info(p):
                version=2 if (p/"new").exists() else 1
                return dict(version=str(version),build=version)
            with patch.object(o,"ROOT",root),patch.object(o,"APP",app),patch.object(o,"inspect_app",side_effect=info):
                with self.assertRaises(ValueError):
                    o.rollback(ident,"bad")
                token=o.rollback_plan(ident)["token"]
                o.rollback(ident,token)
                self.assertTrue((folder/"restored-from.bundle/new").is_file())
                self.assertFalse((app/"new").exists())
