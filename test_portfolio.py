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
