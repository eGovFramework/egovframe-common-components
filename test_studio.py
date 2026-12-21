from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
import unittest
import studio as s


class Studio(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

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
