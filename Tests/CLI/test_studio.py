from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
import unittest
import studio as s


class Studio(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def test_development(self):
        with patch.object(s,"GHOST",self.root), patch.object(s.runtime,"current",return_value={}), patch.object(s.shutil,"which",return_value="/tool"), patch.object(s,"listen",return_value="미감지"), patch.object(s,"launch") as launch:
            p = s.Page("terminal",self.root)
            s.development(p)
            plan = p.execute("develop-omp")
            self.assertIn("TCP 5432",plan["message"])
            launch.assert_not_called()
            (self.root/"package.json").write_text("{}")
            q = s.Page("terminal",self.root)
            s.development(q)
            with self.assertRaises(ValueError):
                q.execute("develop-omp",plan["token"])
            launch.assert_not_called()
            q.execute("develop-omp",q.execute("develop-omp")["token"])
            self.assertEqual([c.args[1] for c in launch.call_args_list],["herdr","omp"])

    def test_codegraph_refuses_linked_index_and_stale_plan(self):
        folder = self.root.resolve()
        (folder/".git").mkdir()
        with patch.object(s.shutil,"which",return_value="/bin/codegraph"), \
                patch.object(s.code_graph.graph_clients,"clients",return_value=[]), \
                patch.object(s.code_graph,"run",return_value="1.6.7") as run:
            page = s.Page("terminal",folder)
            s.code_graph.panel(page)
            token = page.execute("codegraph-init")["token"]
            (folder/".codegraph").symlink_to(folder.parent)
            with self.assertRaises(ValueError):
                page.execute("codegraph-init",token)
            blocked = s.Page("terminal",folder)
            s.code_graph.panel(blocked)
            self.assertFalse({"codegraph-init","codegraph-index","codegraph-sync"} & blocked.actions.keys())
            self.assertTrue(all(call.args[1]=="--version" for call in run.call_args_list))

    def test_agent_registration_preserves_other_servers_and_disabled_entries(self):
        clients = s.code_graph.graph_clients
        path = self.root.resolve()/"mcp.json"
        path.write_text('{"other":42,"mcpServers":{"local":{"command":"abc"}}}')
        clients.register("OMP",path,"/bin/codegraph")
        data = s.json.loads(path.read_text())
        self.assertEqual(data["other"],42)
        self.assertEqual(data["mcpServers"]["local"],{"command":"abc"})
        data["mcpServers"]["codegraph"]["disabled"] = True
        path.write_text(s.json.dumps(data))
        with self.assertRaises(ValueError):
            clients.register("OMP",path,"/bin/codegraph")
        self.assertEqual(s.json.loads(path.read_text()),data)

    def test_agent_registration_rejects_duplicate_keys_without_losing_servers(self):
        clients = s.code_graph.graph_clients
        path = self.root/"mcp.json"
        for original in ('{"mcpServers":{"first":{}},"mcpServers":{"second":{}}}',
                         '{"mcpServers":{"existing":{"command":"first","\\u0063ommand":"second"}}}'):
            with self.subTest(original=original):
                path.write_text(original)
                with self.assertRaisesRegex(ValueError,'중복'):
                    clients.register("OMP",path,"/bin/codegraph")
                self.assertEqual(path.read_text(),original)

    def test_agent_registration_blocks_malformed_and_linked_files(self):
        clients = s.code_graph.graph_clients
        path = self.root.resolve()/"mcp.json"
        path.write_text("{")
        with self.assertRaises(ValueError):
            clients.register("Claude Desktop",path,"/bin/codegraph")
        self.assertEqual(path.read_text(),"{")
        link = path.with_name("link")
        link.symlink_to(path)
        with self.assertRaises(ValueError):
            clients.register("OMP",link,"/bin/codegraph")
        self.assertTrue(link.is_symlink())

    def test_codegraph_preserves_existing_config(self):
        config = self.root/"config.toml"
        config.write_text("[tools]\n")
        with patch.object(s.code_graph,"CONFIG",config),patch.object(s.code_graph,"run") as run:
            with self.assertRaises(ValueError):
                s.code_graph.install()
            run.assert_not_called()
        self.assertEqual(config.read_text(),"[tools]\n")

    def test_java(self):
        (self.root/"pom.xml").write_text("<parent>spring-boot-starter-parent<version>3.3.0</version></parent>org.egovframe")
        (self.root/"gradlew").write_text("exit 1")
        page = s.Page("java",self.root)
        with patch.object(s,"policy",return_value={}),patch.object(s.runtime,"current",return_value={}):
            s.java(page)
        for text in ("전자정부","3.3.0","gradlew"):
            self.assertIn(text,str(page.rows))

    def test_token(self):
        page = s.Page("java")
        page.row("a","b")
        page.action("test","t","do",lambda:"ok")
        with self.assertRaises(ValueError):
            page.execute("test","expired")
        self.assertEqual(page.execute("test",page.execute("test")["token"])["message"],"ok")

    def test_foreign(self):
        with patch.object(s,"ROOT",self.root),patch.object(s,"keg",return_value="/foreign"):
            with self.assertRaises(ValueError):
                s.package("gradle",True)

    def test_db_external(self):
        p = s.Page("database")
        with patch.object(s,"policy",return_value={"database":["redis"]}),patch.object(s,"keg",return_value="/external"),patch.object(s,"brew",return_value="[]"),patch.object(s,"listen",return_value="로컬 사용 중"),patch.object(s,"process_id",return_value="123"):
            s.database(p)
        self.assertFalse(p.actions)

    def test_db_stale(self):
        with patch.object(s,"ROOT",self.root),patch.object(s,"brew") as brew:
            with self.assertRaises(ValueError):
                s.service("redis","stale")
            brew.assert_not_called()

    def test_docker_forbid_other_endpoint(self):
        with self.assertRaises(ValueError):
            s.docker(self.root/"docker.sock","ps")

    def test_container(self):
        page = s.Page("containers")
        sock = self.root/"fake"
        sock.touch()
        row = dict(ID="a"*64,Names="dev",Image="demo",State="running")
        with patch.object(s,"docker",return_value=s.json.dumps(row)) as docker:
            s.container_rows(page,sock,"Docker")
            key = next(iter(page.actions))
            self.assertIn("-stop-",key)
            self.assertEqual(docker.call_count,1)
            page.execute(key,page.execute(key)["token"])
            docker.assert_called_with(sock,"stop","a"*64)

    def test_project(self):
        tools = {n:dict(name=n,version="21.0",default=True) for n in ("java","node","pnpm","maven","python")}
        with patch.object(s.runtime,"catalog",return_value=tools):
            for lang in ("java","node","python"):
                path = self.root.resolve()/lang
                files = s.scaffold("sample",lang)
                s.create_project(path,files)
                self.assertIn("main",(path/".git/HEAD").read_text())
                with self.assertRaises(FileExistsError):
                    s.create_project(path,files)
            with self.assertRaises(ValueError):
                s.scaffold("../escape","java")

    def test_ssh(self):
        (self.root/"config").write_text("# ForwardAgent yes\nHost private-name\n StrictHostKeyChecking=no\n Include /path\n")
        state = s.ssh_review(self.root)
        self.assertIn("호스트 키 확인 완화",state)
        self.assertIn("추가 설정",state)
        self.assertNotIn("private-name",state)
        self.assertNotIn("전달",state)

    def test_access_compact(self):
        apps = ["tailscale-app","protonvpn","adguard","lulu"]
        with patch.object(s.network,"read_profile",return_value=("personal",{"github":True})), \
             patch.object(s,"policy",return_value={"access":apps}), patch.object(s.network,"STATE",self.root), \
             patch.multiple(s.w,HOME=self.root,STATE=self.root), patch.object(s,"ROOT",self.root):
            compact = s.main(["access","status","--compact"])["rows"]
            full = s.main(["access","status"])["rows"]
            self.assertEqual([r["title"] for r in compact],["OpenSSH","SSH 에이전트"])
            self.assertFalse(any(r["buttons"] for r in compact))
            self.assertEqual([b["id"] for r in full for b in r["buttons"]],["github"])
            for action in ("install-tailscale-app","open-protonvpn"):
                with self.assertRaises(ValueError):
                    s.main(["access","plan",action])

    def test_access_profile(self):
        p = s.Page("access")
        with patch.object(s.network,"read_profile",return_value=("public",{"github":False})),patch.object(s.w,"HOME",self.root),patch.object(s.network,"STATE",self.root):
            s.access(p)
        self.assertNotIn("github",p.actions)

    def test_access_skips_damaged_network_records(self):
        snapshot = dict(date="2024-02-29 12:00:00 KST",path="/report.md",weekly=False,values={"Tailscale":"실행 중"},
                        changes=["IPv4 · en1 → en0"],notes=[])
        (self.root/"public.json").write_text(s.json.dumps([None,dict(snapshot,date="2024-02-30 12:00:00"),snapshot]))
        with patch.object(s.network,"read_profile",return_value=("public",{"github":False})), \
             patch.object(s.w,"HOME",self.root),patch.multiple(s.network,HOME=self.root,STATE=self.root):
            page = s.Page("access")
            s.access(page)
        details = {row["title"]:row["detail"] for row in page.rows}
        self.assertIn("다시 점검",details["진단 기록"])
        self.assertEqual(details["Tailscale"],"실행 중")
        self.assertEqual(details[snapshot["date"]],"IPv4 · en1 → en0")
        self.assertEqual(details["최근 네트워크 기록"],snapshot["date"])

    def test_health(self):
        import antivirus as av
        with patch.object(av,"DB",self.root),patch.object(av,"REPORTS",self.root):
            for i,summary in enumerate(["검사한 파일 없음","2개 검사 · 탐지 없음","탐지 또는 검사 한도 초과","오류"]):
                (self.root/f"20240229-{i}.txt").write_text("정기 검사\n"+summary+"\n갱신 실패\nsecret/path")
            text = " ".join(av.health())
            for value in ("대상 없음 1","탐지 없음 1","한도 초과 1","미완료 1","갱신 실패 4","파일 없음"):
                self.assertIn(value,text)
            self.assertNotIn("secret",text)

    def test_profile_restore(self):
        current = dict(profile="si",token="a",rows=[dict(id=k,remove=True,install=False,version="1.0") for k in ("git","uv","gh")])
        with patch.object(s.ops,"STATE",self.root),patch.object(s.ops,"plan",return_value=current):
            with self.assertRaises(ValueError):
                s.ops.checkpoint(self.root,"si","wrong")
            s.ops.checkpoint(self.root,"si","a")
            path = next(self.root.glob("selection-*"))
            current["rows"] = [dict(id="uv",remove=False,install=True),dict(id="git",remove=False,install=False)]
            result = s.ops.recovery(current,path)
            self.assertEqual(result["missing"],["uv"])
            self.assertEqual(result["skipped"],["git","gh"])
            current["profile"]="public"
            with self.assertRaises(ValueError):
                s.ops.recovery(current,path)
            current["profile"]="si"
            path.write_text(path.read_text().replace('"git"','"mise"'))
            with self.assertRaises(ValueError):
                s.ops.recovery(current,path)

    def test_replaced_install(self):
        path = self.root/"redis"
        path.mkdir()
        receipt = path/"INSTALL_RECEIPT.json"
        receipt.write_text("first")
        with patch.object(s,"ROOT",self.root),patch.object(s,"keg",return_value=str(path)),patch.object(s,"brew") as brew:
            (self.root/"redis.json").write_text(s.identity("redis"))
            self.assertTrue(s.owns("redis"))
            receipt.write_text("reinstalled")
            with self.assertRaises(ValueError):
                s.package("redis",True)
            brew.assert_not_called()

    def test_service_plan_expires(self):
        with patch.object(s,"ROOT",self.root),patch.object(s,"policy",return_value={"database":["redis"]}),patch.object(s,"keg",return_value="/owned"),patch.object(s,"owns",return_value=True),patch.object(s,"service_states",return_value={"redis":"none"}),patch.object(s,"listen",return_value="리스너 미감지"),patch.object(s,"process_id",return_value=""):
            p = s.Page("database")
            s.database(p)
            token = p.execute("run-redis")["token"]
            with patch.object(s,"listen",return_value="로컬 사용 중"):
                q = s.Page("database")
                s.database(q)
                with self.assertRaises(ValueError):
                    q.execute("run-redis",token)
