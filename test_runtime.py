import unittest
from unittest.mock import patch
from tempfile import TemporaryDirectory
from pathlib import Path
import runtime as r


class Runtimes(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.tools = {n+"@1":dict(name=n,id=n+"@1",version="1.0",default=True) for n in ("node","java")}
        patches = patch.multiple(r,ROOT=self.root/"state",GLOBAL=self.root/"global",INSTALLS=self.root/"installs",
                                 current=lambda:{},catalog=lambda:self.tools)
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

    def test_scan(self):
        (self.root/"gradlew").write_text("exit 1")
        (self.root/".nvmrc").write_text("v22")
        (self.root/"pom.xml").write_text("<java.version>1.8</java.version>")
        hints = str(r.inspect(self.root,{"node":"26.0","java":"zulu-8.99"}))
        for part in ("gradlew","홈과 다름","홈 일치"):
            self.assertIn(part,hints)
