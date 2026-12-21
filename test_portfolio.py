import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch
import portfolio as p


class Inventory(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.project = self.home/"Developer/si/api"
        self.project.mkdir(parents=True)
        override = patch.object(p.w,"HOME",self.home)
        override.start()
        self.addCleanup(override.stop)

    def test_custom_location(self):
        import studio
        folder = self.home/"외부 작업"
        folder.mkdir()
        self.assertTrue(studio.main(["root","set",str(folder)])["custom"])
        self.assertEqual(p.project_root(),folder)
        (folder/"si/app").mkdir(parents=True)
        (folder/"si/app/package.json").touch()
        self.assertEqual(list(p.candidates(["si"])),[("si",folder/"si/app")])
        with patch.object(studio,"policy",return_value={"projects":["si"]}):
            self.assertIn(str(folder/"si"),studio.main(["projects"])["rows"][0]["detail"])
        folder.rename(self.home/"detached")
        with self.assertRaises(ValueError):
            p.project_root()
        self.assertFalse(studio.main(["root","reset"])["custom"])
        self.assertTrue(self.project.exists())

    def test_invalid_location(self):
        alias = self.home/"alias"
        alias.symlink_to(self.project)
        for path in [alias,self.home,Path("/"),self.home/"missing",Path("relative")]:
            with self.assertRaises(ValueError):
                p.location(["set",str(path)])
        (self.project/"public").symlink_to(self.home)
        with self.assertRaises(ValueError):
            p.location(["set",str(self.project)])

    def test_stack(self):
        (self.project/"pom.xml").write_text("org.egovframe spring-boot <java.version>17</java.version>")
        (self.project/".nvmrc").write_text("24")
        with patch.object(p.runtime,"current",return_value={"java":"temurin-21.0","node":"24.1"}):
            item = p.inventory(["si"])["projects"][0]
        self.assertTrue({"Maven","Spring Boot","eGovFrame"}<=set(item["stack"]))
        self.assertTrue(item["attention"])
        self.assertIn("홈 일치",str(item["notes"]))

    def test_boundary(self):
        (self.project/"pom.xml").touch()
        (self.project.parent/"alias").symlink_to(self.project)
        self.assertEqual(len(list(p.candidates(["si"]))),1)
        with self.assertRaises(ValueError):
            list(p.candidates([".."]))

    def test_branch(self):
        p.w.run("/usr/bin/git","init","-b","main",self.project)
        self.assertEqual(p.branch(self.project),"main")
