import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import studio as s


class Containers(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.sock = self.root/"socket"
        self.sock.touch()

    def rows(self,state,name="app"):
        data = dict(ID="b"*64,Names=name,Image="demo",State=state)
        page = s.Page("containers")
        with patch.object(s,"docker",return_value=json.dumps(data)):
            s.container_rows(page,self.sock,"OrbStack")
        return page

    def test_lifecycle(self):
        running = self.rows("running")
        self.assertEqual([a["label"] for a in running.rows[0]["buttons"]],["중지","재시작","일시 정지"])
        self.assertEqual(len(self.rows("paused").actions),1)
        self.assertFalse(self.rows("running","k8s_test").actions)
        stopped = self.rows("exited")
        key = "OrbStack-rm-"+"b"*64
        token = stopped.execute(key)["token"]
        with patch.object(s,"docker",return_value="b"*64) as docker:
            with self.assertRaises(ValueError):
                running.execute(key,token)
            with self.assertRaises(ValueError):
                self.rows("created").execute(key,token)
            docker.assert_not_called()
            stopped.execute(key,token)
            docker.assert_called_once_with(self.sock,"rm","b"*64)

    def test_editor(self):
        with patch.object(s.ops,"ROOT",self.root/"support"):
            for file in ("Dockerfile","docker-compose.yml","deployment.yaml"):
                data = dict(folder=str(self.root),file=file)
                data.update(s.ct.editor("read",data))
                data["token"] = s.ct.editor("check",data)["token"]
                s.ct.editor("save",data)
                saved = (self.root/file).read_text()
                with self.assertRaises(ValueError):
                    s.ct.editor("save",data)
                data.update(s.ct.editor("read",data))
                data["text"] += "# 수정\n"
                result = s.ct.editor("check",data)
                self.assertIn("수정",result["diff"])
                data.update(token=result["token"])
                s.ct.editor("save",data)
                self.assertEqual(next((self.root/"support/backups").glob("*/"+file)).read_text(),saved)

    def test_editor_previews_final_newlines_without_changing_saved_bytes(self):
        path = self.root/"Dockerfile"
        path.write_text("FROM third:tag")
        data = dict(folder=str(self.root),file=path.name)
        marker = "\\ 마지막 줄에 줄바꿈 없음"
        with patch.object(s.ops,"ROOT",self.root/"support"):
            for text,expected in [
                ("FROM fourth:tag",["-FROM third:tag",marker,"+FROM fourth:tag",marker]),
                ("FROM fourth:tag\n",["-FROM fourth:tag",marker,"+FROM fourth:tag"]),
                ("FROM fourth:tag",["-FROM fourth:tag","+FROM fourth:tag",marker]),
            ]:
                with self.subTest(text=text,expected=expected):
                    data.update(s.ct.editor("read",data))
                    self.assertEqual(s.ct.editor("check",data)["diff"],"")
                    data["text"] = text
                    preview = s.ct.editor("check",data)
                    self.assertEqual(preview["diff"].splitlines()[3:],expected)
                    data["token"] = preview["token"]
                    s.ct.editor("save",data)
                    self.assertEqual(path.read_bytes(),text.encode())

    def test_invalid_files(self):
        for name,text in (("compose.yaml","services: ["),("Dockerfile","RUN echo no"),("deployment.yaml","test: yes")):
            with self.assertRaises(ValueError):
                s.ct.validate(name,text)
        (self.root/"Dockerfile").symlink_to(self.sock)
        for file in ("Dockerfile","../Dockerfile",".env"):
            with self.assertRaises(ValueError):
                s.ct.editor("read",dict(folder=str(self.root),file=file))

    def test_project_actions(self):
        path = self.root/"compose.yaml"
        path.write_text("services: {}")
        (self.root/"Dockerfile").write_text("FROM scratch")
        page = s.Page("containers",self.root)
        page.tag,page.service = "demo:dev","api"
        s.ct.project_actions(page,self.sock,"test")
        key = "project-test-compose.yaml-up"
        token = page.execute(key)["token"]
        with patch.object(s.ct,"project_command") as command:
            page.execute(key,token)
            command.assert_called_once_with(self.sock,path,"up","api")
            path.write_text("services: {web: {image: demo}}")
            fresh = s.Page("containers",self.root)
            fresh.tag,fresh.service = page.tag,page.service
            s.ct.project_actions(fresh,self.sock,"test")
            with self.assertRaises(ValueError):
                fresh.execute(key,token)
            command.assert_called_once()

    def context(self):
        return {"current-context":"orbstack","contexts":[{"name":"orbstack","context":{"user":"u","cluster":"c"}}],
                "clusters":[{"name":"c","cluster":{"server":"https://127.0.0.1:1234"}}],
                "users":[{"name":"u","user":{"client-key-data":"REDACTED"}}]}

    def test_remote_guard(self):
        for field,value in (("server","https://example.com"),("proxy-url","http://remote"),("insecure-skip-tls-verify",True)):
            data = self.context()
            data["clusters"][0]["cluster"][field] = value
            with self.assertRaises(ValueError):
                s.ct.local_context(data)
        data = self.context()
        data["users"][0]["user"]["exec"] = {}
        with self.assertRaises(ValueError):
            s.ct.local_context(data)

    def test_deployment(self):
        record = dict(kind="Deployment",metadata=dict(name="sample",uid="abc",resourceVersion="42"),spec=dict(replicas=2))
        for namespace in ["default","kube-system"]:
            page = s.Page("containers")
            page.namespace = namespace
            with patch.object(s.ct,"kubectl",side_effect=[json.dumps(self.context()),json.dumps(dict(items=[record])),"ok"]) as run:
                s.ct.kubernetes(page)
                if namespace=="kube-system":
                    self.assertFalse(page.actions)
                    continue
                key = "deploy-sample--1"
                page.execute(key,page.execute(key)["token"])
                self.assertIn("--resource-version=42",run.call_args.args)
                self.assertIn("--replicas=1",run.call_args.args)

    def test_manifest_approval(self):
        page = s.Page("containers",self.root)
        page.namespace = "default"
        page.request = "apply-deployment.yaml"
        filename = self.root/"deployment.yaml"
        filename.write_text(s.ct.template(filename.name,{"replicas":3}))
        replies = [json.dumps(self.context()),'{"items":[]}',"deployment.apps/web","deployment.apps/web"]
        with patch.object(s.ct,"kubectl",side_effect=replies+["deployment.apps/web","deployment.apps/web"]) as run:
            s.ct.kubernetes(page)
            preview = page.execute(page.request)
            self.assertIn("서버 검증",preview["message"])
            self.assertIn("--dry-run=server",run.call_args.args)
            page.execute(page.request,preview["token"])
            self.assertNotIn("--dry-run=server",run.call_args.args)
            self.assertIn("replicas: 3",run.call_args.kwargs["text"])
        with patch.object(s.ct,"kubectl",side_effect=replies[:2]+["secret/private"]) as run:
            other = s.Page("containers",self.root)
            other.namespace,other.request = page.namespace,page.request
            with self.assertRaises(ValueError):
                s.ct.kubernetes(other)
            self.assertEqual(run.call_count,3)

    def test_replaced_project_needs_a_new_read_and_approval(self):
        with patch.object(s.ops,"ROOT",self.root/"support"):
            for existing in (False,True):
                folder=self.root/str(existing)
                folder.mkdir()
                file=folder/"Dockerfile"
                if existing:
                    file.write_text("FROM scratch\n")
                data=dict(folder=str(folder),file=file.name)
                data.update(s.ct.editor("read",data))
                data["text"]+="RUN true\n"
                data["token"]=s.ct.editor("check",data)["token"]
                folder.rename(self.root/("moved-"+folder.name))
                folder.mkdir()
                if existing:
                    file.write_text("FROM scratch\n")
                for action in ("check","save"):
                    with self.subTest(existing=existing,action=action),self.assertRaisesRegex(ValueError,"다시 열어"):
                        s.ct.editor(action,data)
                self.assertEqual(s.ct.source(file),"FROM scratch\n" if existing else None)
                data["revision"]=s.ct.editor("read",data)["revision"]
                with self.assertRaisesRegex(ValueError,"다시 확인"):
                    s.ct.editor("save",data)
                data["token"]=s.ct.editor("check",data)["token"]
                s.ct.editor("save",data)
                self.assertEqual(file.read_text(),data["text"])

    def test_editor_preserves_concurrent_edit(self):
        path = self.root/"compose.yml"
        path.write_text("services: {}\n")
        data = dict(folder=str(self.root),file=path.name)
        data.update(s.ct.editor("read",data))
        data["text"] = s.ct.template(path.name,{"app":"api","host":8742,"port":8080})
        self.assertIn("127.0.0.1:8742:8080",data["text"])
        data["token"] = s.ct.editor("check",data)["token"]
        data["text"] += "# changed\n"
        with self.assertRaises(ValueError):
            s.ct.editor("save",data)
        path.write_text("services: {} # external")
        with self.assertRaises(ValueError):
            s.ct.editor("save",data)
        self.assertEqual(path.read_text(),"services: {} # external")

    def test_project_discovery(self):
        for name in s.ct.COMPOSE+s.ct.MANIFESTS:
            self.assertIn(name,s.portfolio.MARKERS)
