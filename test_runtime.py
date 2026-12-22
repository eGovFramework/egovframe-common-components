import json
import os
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
                                 current=lambda:{},catalog=lambda:self.tools.copy())
        patches.start()
        self.addCleanup(patches.stop)
        for tool in self.tools.values():
            r.target(tool).mkdir(parents=True)

    def apply(self,action,ident,folder=None):
        token = r.change(action,ident,folder)["token"]
        r.change(action,ident,folder,token)

    def test_project(self):
        self.apply("project","node@1",self.root)
        self.apply("project","java@1",self.root)
        self.apply("restore","all",self.root)
        self.assertEqual(r.owned(self.root/".mise.local.toml"),{"node":"1.0"})
        self.assertFalse(r.GLOBAL.exists())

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
            r.target(t).rmdir()
        with patch.object(r,"install",side_effect=[None,ValueError()]),patch.object(r,"uninstall") as undo:
            with self.assertRaises(ValueError):
                self.apply("defaults","all")
            undo.assert_called_once_with(self.tools["node@1"])
        self.assertFalse(r.GLOBAL.exists())

    def test_mise_inventory_external_pin_alias_and_restore(self):
        version = "temurin-17.0.12+7"
        path = r.INSTALLS/"java"/version
        path.mkdir()
        (path.parent/"17").symlink_to(path)
        (path.parent/"latest").symlink_to(path)
        with patch.object(r,"project_usage",return_value=([],[],[])),patch.object(r,"diagnostics",return_value={}), \
             patch.object(r,"external_installs",return_value=[]):
            rows = r.status(None)["rows"]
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
        path.rmdir()
        with self.assertRaises(ValueError):
            r.change("project",row["id"],self.root,token)
        self.assertFalse((self.root/".mise.local.toml").exists())

    def test_external_versions_read_only(self):
        cellar = self.root/"Cellar"
        (cellar/"openjdk@17/17.0.8_1").mkdir(parents=True)
        (cellar/"python@3.11/3.11.5").mkdir(parents=True)
        jdk = self.root/"Library/Java/JavaVirtualMachines/local.jdk/Contents/Home"
        jdk.mkdir(parents=True)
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
        path.rmdir()
        with patch.object(r,"mise",side_effect=lambda *args:path.mkdir()) as mise:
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
