import json
import os
import shutil
import unittest
from unittest.mock import patch
from tempfile import TemporaryDirectory
from pathlib import Path
import runtime as r


class Runtimes(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.tools = {n+"@1":dict(name=n,id=n+"@1",version="1.0",default=True) for n in ("node","java")}
        patches = patch.multiple(r,ROOT=self.root/"state",GLOBAL=self.root/"global",INSTALLS=self.root/"installs",
                                 catalog=lambda:self.tools.copy())
        patches.start()
        self.addCleanup(patches.stop)
        (self.root/"mise").touch()
        commands = patch.multiple(r.w,BREW=self.root/"brew",run=lambda *args,**kwargs:"{}")
        commands.start()
        self.addCleanup(commands.stop)
        for tool in self.tools.values():
            self.launcher(r.target(tool)/"bin"/tool["name"])

    def launcher(self,path):
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text("#!/bin/sh\nexit 1\n")
        path.chmod(0o755)

    def status(self):
        with patch.object(r,"project_usage",return_value=([],[],[])),patch.object(r,"diagnostics",return_value={}), \
             patch.object(r,"external_installs",return_value=[]):
            return r.status(None)

    def apply(self,action,ident,folder=None):
        token = r.change(action,ident,folder)["token"]
        r.change(action,ident,folder,token)

    def test_project(self):
        self.apply("project","node@1",self.root)
        self.apply("project","java@1",self.root)
        self.apply("restore","all",self.root)
        self.assertEqual(r.owned(self.root/".mise.local.toml"),{"node":"1.0"})
        self.assertFalse(r.GLOBAL.exists())

    def test_project_restore_preserves_exact_original_or_absence(self):
        self.tools["node@24"] = dict(name="node",id="node@24",version="24.0.0",default=False)
        self.launcher(r.target(self.tools["node@24"])/"bin/node")
        config = self.root/".mise.local.toml"
        header = b"# Managed by MARU WorkBench\r\n[tools]\r\n"
        for original in (None,header,header.replace(b"\r\n",b"\n"),
                         header+b'node = "1.0"\r\n',header+b'java = "1.0"\n'):
            with self.subTest(original=original):
                if original is not None:
                    config.write_bytes(original)
                self.apply("project","node@24",self.root)
                self.assertEqual(r.owned(config)["node"],"24.0.0")
                self.apply("restore","all",self.root)
                if original is None:
                    self.assertFalse(config.exists())
                else:
                    self.assertEqual(config.read_bytes(),original)

    def test_approval_protects_existence_and_exact_line_endings(self):
        config = self.root/".mise.local.toml"
        for replacement in (r.render({}),r.render({}).replace("\n","\r\n")):
            token = r.change("project","node@1",self.root)["token"]
            config.write_bytes(replacement.encode())
            with self.assertRaisesRegex(ValueError,"변경"):
                r.change("project","node@1",self.root,token)
            self.assertEqual(config.read_bytes(),replacement.encode())
        self.apply("project","node@1",self.root)
        token = r.change("restore","all",self.root)["token"]
        history = next(r.ROOT.glob("*.backup"))
        backup = history.read_bytes()
        current = config.read_bytes()
        record = json.loads(backup)
        for replacement in (r.render({}),None):
            history.write_text(json.dumps(dict(record,beforeText=replacement)))
            with self.assertRaisesRegex(ValueError,"변경"):
                r.change("restore","all",self.root,token)
            self.assertEqual(config.read_bytes(),current)
        history.write_bytes(backup)
        edited = current.replace(b"\n",b"\r\n")
        config.write_bytes(edited)
        for approval in (None,token):
            with self.assertRaisesRegex(ValueError,"변경"):
                r.change("restore","all",self.root,approval)
            self.assertEqual(config.read_bytes(),edited)
            self.assertEqual(history.read_bytes(),backup)

    def test_legacy_backups_restore_saved_pins_or_remove_new_file(self):
        config = self.root/".mise.local.toml"
        history = r.ROOT/(r.digest(str(config))+".backup")
        for before in ({},{"java":"1.0"}):
            config.write_text(r.render({"node":"1.0"}))
            r.write(history,json.dumps(dict(dest=str(config),project=r.project_identity(self.root),
                                            before=before,after={"node":"1.0"})))
            self.apply("restore","all",self.root)
            if before:
                self.assertEqual(config.read_text(),r.render(before))
            else:
                self.assertFalse(config.exists())

    def test_malformed_backup_rejects_plan_and_old_approval_without_writes(self):
        self.apply("project","node@1",self.root)
        config = self.root/".mise.local.toml"
        original = config.read_bytes()
        token = r.change("restore","all",self.root)["token"]
        history = next(r.ROOT.glob("*.backup"))
        valid = json.loads(history.read_text())
        for record in ([], {}, dict(valid,before=[]), dict(valid,before={"node":[]}),
                       dict(valid,before={"node":"../unsafe"}), dict(valid,after={"node":{}}),
                       dict(valid,project=[[],0,None]), dict(valid,dest=[]),
                       dict(valid,beforeText=[]), dict(valid,beforeText=r.render({"java":"1.0"})),
                       dict(valid,beforeText=r.render({})+"[env]\nMALICIOUS = '1'\n")):
            with self.subTest(record=record):
                content = json.dumps(record)
                history.write_text(content)
                for approval in (None,token):
                    with self.assertRaisesRegex(ValueError,"백업"):
                        r.change("restore","all",self.root,approval)
                    self.assertEqual(config.read_bytes(),original)
                    self.assertEqual(history.read_text(),content)

    def test_restore_requires_saved_launchers_at_plan_and_apply(self):
        self.tools["node@2"] = dict(name="node",id="node@2",version="2.0",default=False)
        self.launcher(r.target(self.tools["node@2"])/"bin/node")
        saved = r.target(self.tools["node@1"])/"bin/node"
        for action,folder,config in (("project",self.root,self.root/".mise.local.toml"),("default",None,r.GLOBAL)):
            with self.subTest(action=action),patch.object(r,"mise") as mise:
                self.apply(action,"node@1",folder)
                self.apply(action,"node@2",folder)
                original = config.read_bytes()
                token = r.change("restore","all",folder)["token"]
                saved.unlink()
                with self.assertRaisesRegex(ValueError,"실행 파일"):
                    r.change("restore","all",folder,token)
                with self.assertRaisesRegex(ValueError,"실행 파일"):
                    r.change("restore","all",folder)
                shutil.rmtree(r.target(self.tools["node@1"]))
                with self.assertRaisesRegex(ValueError,"실행 파일"):
                    r.change("restore","all",folder)
                self.assertEqual(config.read_bytes(),original)
                self.launcher(saved)
                self.apply("restore","all",folder)
                self.assertEqual(r.owned(config),{"node":"1.0"})
                mise.assert_not_called()

    def test_truncated_receipt_is_isolated_and_cannot_authorize_removal(self):
        node,java = self.tools["node@1"],self.tools["java@1"]
        r.write(r.receipt(node),"{")
        r.write(r.receipt(java),json.dumps(r.w.fingerprint(r.target(java))))
        status = self.status()
        rows = {row["id"]:row for row in status["rows"]}
        self.assertTrue(rows["node@1"]["installed"])
        self.assertFalse(rows["node@1"]["managed"])
        self.assertTrue(rows["java@1"]["managed"])
        self.assertIn(r.receipt(node).name," ".join(status["warnings"]))
        with self.assertRaisesRegex(ValueError,"외부 설치 보호"):
            r.change("remove","node@1",None)
        self.assertEqual(r.receipt(node).read_text(),"{")

    def test_project_approval_and_restore_belong_to_one_directory(self):
        project = self.root/"project"
        project.mkdir()
        config = project/".mise.local.toml"
        plan = r.change("project","java@1",project)
        project.rename(self.root/"first")
        project.mkdir()
        with self.assertRaises(ValueError):
            r.change("project","java@1",project,plan["token"])
        self.assertFalse(config.exists())
        self.apply("project","java@1",project)
        restore = r.change("restore","all",project)
        original = config.read_text()
        project.rename(self.root/"second")
        project.mkdir()
        config.write_text(original)
        with self.assertRaises(ValueError):
            r.change("restore","all",project,restore["token"])
        with self.assertRaises(ValueError):
            r.change("restore","all",project)
        self.assertEqual(config.read_text(),original)

    def test_project_approval_protects_new_user_settings(self):
        plan = r.change("project","java@1",self.root)
        config = self.root/".mise.local.toml"
        config.write_text('[tools]\nnode = "22"\n')
        with self.assertRaises(ValueError):
            r.change("project","java@1",self.root,plan["token"])
        self.assertEqual(config.read_text(),'[tools]\nnode = "22"\n')

    def test_existing(self):
        r.GLOBAL.write_text("[tools]\n")
        with self.assertRaises(ValueError):
            self.apply("defaults","all")

    def test_stale(self):
        token = r.change("defaults","all",None)["token"]
        self.apply("default","node@1")
        with self.assertRaises(ValueError):
            r.change("defaults","all",None,token)
        self.apply("restore","all")
        self.assertFalse(r.GLOBAL.exists())

    def test_foreign(self):
        with self.assertRaises(ValueError):
            self.apply("remove","node@1")

    def test_failure(self):
        for t in self.tools.values():
            shutil.rmtree(r.target(t))
        with patch.object(r,"install",side_effect=[None,ValueError()]),patch.object(r,"uninstall") as undo:
            with self.assertRaises(ValueError):
                self.apply("defaults","all")
            undo.assert_called_once_with(self.tools["node@1"])
        self.assertFalse(r.GLOBAL.exists())

    def test_damaged_install_is_not_active_pinned_reinstalled_or_removed(self):
        tool = self.tools["java@1"]
        path = r.target(tool)
        binary = path/"bin/java"
        token = r.change("project","java@1",self.root)["token"]
        shutil.rmtree(path/"bin")
        r.write(r.receipt(tool),json.dumps(r.w.fingerprint(path)))
        active = {"java":[dict(installed=True,active=True,version="1.0",install_path=str(path))]}
        with patch.object(r.w,"run",return_value=json.dumps(active)),patch.object(r,"mise") as mise:
            status = self.status()
            row = next(row for row in status["rows"] if row["id"]=="java@1")
            self.assertFalse(row["installed"] or row["managed"] or row["active"])
            self.assertNotIn("java",status["home"])
            with self.assertRaisesRegex(ValueError,"실행 파일"):
                r.change("project","java@1",self.root,token)
            for action,ident,folder in (("install","java@1",None),("project","java@1",self.root),
                                        ("default","java@1",None),("defaults","all",None),("remove","java@1",None)):
                with self.assertRaisesRegex(ValueError,"실행 파일"):
                    r.change(action,ident,folder)
            binary.parent.mkdir()
            binary.write_text("incomplete")
            with self.assertRaisesRegex(ValueError,"실행 파일"):
                r.change("project","java@1",self.root)
            self.assertEqual(binary.read_text(),"incomplete")
            self.assertFalse((self.root/".mise.local.toml").exists())
            mise.assert_not_called()
            self.launcher(binary)
            self.assertEqual(r.current(),{"java":"1.0"})

    def test_incomplete_mise_install_preserved_without_receipt_or_pin(self):
        tool = self.tools["java@1"]
        path = r.target(tool)
        shutil.rmtree(path)
        with patch.object(r,"mise",side_effect=lambda *args:path.mkdir()):
            with self.assertRaisesRegex(ValueError,"실행 파일"):
                self.apply("project","java@1",self.root)
        self.assertTrue(path.is_dir())
        self.assertFalse(r.receipt(tool).exists())
        self.assertFalse((self.root/".mise.local.toml").exists())

    def test_mise_launcher_layouts(self):
        self.launcher(r.INSTALLS/"maven/3.9.16/apache-maven-3.9.16/bin/mvn")
        self.launcher(r.INSTALLS/"pnpm/10.34.10/pnpm")
        self.launcher(r.INSTALLS/"python/3.14.11/bin/python3.14")
        (r.INSTALLS/"python/3.14.11/bin/python3").symlink_to("python3.14")
        rows = self.status()["rows"]
        self.assertEqual({row["name"] for row in rows if row["installed"]},set(r.TOOLS))

    def test_mise_inventory_external_pin_alias_and_restore(self):
        version = "temurin-17.0.12+7"
        path = r.INSTALLS/"java"/version
        self.launcher(path/"bin/java")
        (path.parent/"17").symlink_to(path)
        (path.parent/"latest").symlink_to(path)
        rows = self.status()["rows"]
        extras = [row for row in rows if row["id"] not in self.tools]
        self.assertEqual([row["version"] for row in extras],[version])
        row = extras[0]
        self.assertFalse(row["managed"])
        self.apply("default",row["id"])
        self.assertEqual(r.owned(r.GLOBAL),{"java":version})
        self.apply("restore","all")
        self.assertFalse(r.GLOBAL.exists())
        with self.assertRaises(ValueError):
            self.apply("remove",row["id"])
        token = r.change("project",row["id"],self.root)["token"]
        shutil.rmtree(path)
        with self.assertRaises(ValueError):
            r.change("project",row["id"],self.root,token)
        self.assertFalse((self.root/".mise.local.toml").exists())

    def test_external_versions_read_only(self):
        cellar = self.root/"Cellar"
        self.launcher(cellar/"openjdk@17/17.0.8_1/bin/java")
        self.launcher(cellar/"python@3.11/3.11.5/libexec/bin/python3")
        (cellar/"node/24.0.0").mkdir(parents=True)
        jdk = self.root/"Library/Java/JavaVirtualMachines/local.jdk/Contents/Home"
        self.launcher(jdk/"bin/java")
        (jdk/"release").write_text('JAVA_VERSION="21.0.1"\nPRIVATE="hidden"\n')
        with patch.multiple(r.w,HOME=self.root,CELLAR=cellar), \
             patch.object(r,"project_usage",return_value=([],[],[])),patch.object(r,"diagnostics",return_value={}), \
             patch.object(r,"SYSTEM_JDK",self.root/"system"):
            rows = r.status(None)["rows"]
        versions = {row["version"]:row for row in rows if row["source"]!="mise"}
        self.assertEqual(set(versions),{"17.0.8","3.11.5","21.0.1"})
        self.assertNotIn("hidden",str(versions))
        with self.assertRaises(ValueError):
            self.apply("default",versions["21.0.1"]["id"])

    def test_project_install_is_confirmed_and_shared(self):
        path = r.target(self.tools["java@1"])
        shutil.rmtree(path)
        with patch.object(r,"mise",side_effect=lambda *args:self.launcher(path/"bin/java")) as mise:
            plan = r.change("project","java@1",self.root)
            mise.assert_not_called()
            self.assertIn(str(path),plan["message"])
            self.assertIn(str(self.root/".mise.local.toml"),plan["message"])
            r.change("project","java@1",self.root,plan["token"])
            mise.assert_called_once_with("install","java@1.0")
        self.assertEqual(r.owned(self.root/".mise.local.toml"),{"java":"1.0"})
        self.apply("restore","all",self.root)
        self.assertTrue(path.is_dir())
        self.assertFalse(r.GLOBAL.exists())

    def test_project_versions_are_not_conflated(self):
        legacy = self.root/"legacy"
        legacy.mkdir()
        (legacy/"build.gradle.kts").write_text("// jvmToolchain(21)\njava { languageVersion.set(JavaLanguageVersion.of(17)) }")
        modern = self.root/"modern"
        modern.mkdir()
        (modern/".mise.toml").write_text('[env]\njava="PRIVATE"\n[tools]\njava="temurin-21.0.1+12"\n')
        (modern/"package.json").write_text('{"engines":{"node":">=20 <23"}}')
        (modern/".tool-versions").write_text("python 3.11\n")
        with patch("studio.policy",return_value={"projects":["personal"]}), \
             patch("portfolio.candidates",return_value=[("personal",legacy),("personal",modern)]):
            projects,notes,warnings = r.project_usage(modern,{"java":"temurin-17.0.12+7"})
        self.assertFalse(warnings)
        self.assertNotIn("PRIVATE",str(notes))
        self.assertIn("홈과 다름",str(notes))
        def consumers(name,version):
            return [p["path"] for p in r.consumers(dict(name=name,version=version),projects)]
        self.assertEqual(consumers("java","temurin-17.0.12+7"),[str(legacy)])
        self.assertEqual(consumers("java","temurin-21.0.1+12"),[str(modern)])
        self.assertFalse(consumers("java","temurin-21.0.1+13"))
        self.assertEqual(consumers("python","3.11.2"),[str(modern)])
        self.assertEqual(consumers("node","22.0.1"),[str(modern)])
        self.assertFalse(consumers("node","23.0.1"))

    def test_declared_version_protected_at_apply(self):
        t = self.tools["java@1"]
        r.write(r.receipt(t),json.dumps(r.w.fingerprint(r.target(t))))
        with patch("studio.policy",return_value={"projects":["personal"]}), \
             patch("portfolio.candidates",return_value=[("personal",self.root)]),patch.object(r,"mise") as mise:
            plan = r.change("remove","java@1",None)
            (self.root/".java-version").write_text("1")
            with self.assertRaisesRegex(ValueError,"프로젝트"):
                r.change("remove","java@1",None,plan["token"])
            mise.assert_not_called()

    def test_diagnostics_do_not_expose_environment_or_config(self):
        (self.root/".zshrc").write_text("PRIVATE")
        custom = self.root/"PRIVATE"
        custom.mkdir()
        (custom/"java").touch(mode=0o755)
        (r.INSTALLS.parent/"shims").mkdir()
        (r.INSTALLS.parent/"shims/java").touch(mode=0o755)
        with patch.object(r.w,"HOME",self.root), \
             patch.dict(os.environ,{"PATH":f"{custom}:{custom}::{r.INSTALLS.parent}/shims","JAVA_HOME":str(custom),
                                    "ACCESS_TOKEN":"PRIVATE"},clear=True):
            report = r.main(["diagnostics"])
        self.assertNotIn("PRIVATE",str(report))
        self.assertIn("중복",str(report["issues"]))
        self.assertIn("상대 경로",str(report["issues"]))
        self.assertIn("mise shim",str(report["issues"]))
        self.assertEqual(report["variables"]["JAVA_HOME"],"설정됨")
        self.assertIn(str(self.root/".zshrc"),report["files"])

    def test_scan(self):
        (self.root/"gradlew").write_text("exit 1")
        (self.root/".nvmrc").write_text("v22")
        (self.root/"pom.xml").write_text("<java.version>1.8</java.version>")
        hints = str(r.inspect(self.root,{"node":"26.0","java":"zulu-8.99"}))
        for part in ("gradlew","홈과 다름","홈 일치"):
            self.assertIn(part,hints)
