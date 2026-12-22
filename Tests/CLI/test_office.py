import json
from datetime import date, timedelta
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import office as o


class OfficeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.profile = "personal"
        self.spec = self.root/"docs/maru-office-v1.json"
        self.spec.parent.mkdir()
        self.spec.write_text(json.dumps(dict(version=1,primary="outlook",alternate="proton",recovery="google",
                                             reviewDays=90,profiles={k:{"openServices":True} for k in o.network.LABELS})))
        self.urls = []
        def run(cmd, *args):
            if cmd == "/usr/bin/open":
                self.urls.append(args[0])
                return 0,"",""
            return 0, "연결됨\n"+str(self.root), ""
        for ctx in (patch.object(o,"ROOT",self.root/"office"), patch.object(o,"APPS",[self.root]),
                    patch.object(o.network,"run",run),
                    patch.object(o.network,"read_profile",lambda:(self.profile,{"valid":True}))):
            ctx.start()
            self.addCleanup(ctx.stop)

    def test_no_implicit_open(self):
        result = json.loads(o.execute(["select","google"]))
        self.assertEqual(result["selected"],"google")
        self.assertEqual(result["profile"],"개발환경")
        self.assertEqual(o.execute(["summary"]), "Outlook 0/3 · Proton 0/4 · Google 0/5")
        self.assertEqual(self.urls,[])

    def test_profile_isolation(self):
        o.execute(["check","google","drive","pass"])
        self.assertIn("Google 1/5",o.execute(["summary"]))
        for key, label in (("public","운영환경"),("si","실행환경")):
            self.profile = key
            state = json.loads(o.execute(["status"]))
            self.assertEqual(state["profile"],label)
            self.assertFalse(state["enabled"])
            self.assertIn("Google 0/5",o.execute(["summary"]))
            with self.assertRaises(ValueError):
                o.execute(["open","gmail","web"])
        self.assertEqual(self.urls,[])

    def test_approved_targets_only(self):
        o.execute(["open","people","web"])
        self.assertEqual(self.urls,["https://outlook.office.com/people/"])
        for args in [["open","https://invalid.example","web"],["open","gmail","app"],
                     ["check","proton","../private","pass"],["select","untrusted"]]:
            with self.assertRaises(ValueError):
                o.execute(args)

    def test_unsafe_config(self):
        self.spec.write_text("[]")
        self.assertFalse(json.loads(o.execute(["status"]))["enabled"])
        with self.assertRaises(ValueError):
            o.execute(["open","mail","web"])

    def test_invalid_office_policy_denies_launch(self):
        spec = json.loads(self.spec.read_text())
        for version, allowed in ((True,True), (2,True), (1,1)):
            spec["version"] = version
            spec["profiles"]["personal"]["openServices"] = allowed
            self.spec.write_text(json.dumps(spec))
            self.assertFalse(json.loads(o.execute(["status"]))["valid"])
            with self.assertRaises(ValueError):
                o.execute(["open","mail","web"])
        self.assertFalse(self.urls)

    def test_review(self):
        old = str(date.today()-timedelta(days=90))
        self.assertEqual(o.review(dict(date=old,result="pass"),90),"재점검")
        for action, label in (("fail","조치 필요"),("pass","확인"),("reset","미점검")):
            state = json.loads(o.execute(["check","outlook","login",action]))
            self.assertEqual(state["groups"][0]["checks"][0]["status"],label)

    def test_samples(self):
        paths = [Path(json.loads(o.execute(["samples"]))["samples"]) for _ in range(2)]
        self.assertNotEqual(*paths)
        for folder in paths:
            self.assertIn(b"example.invalid",(folder/"maru.vcf").read_bytes())
            self.assertIn(b"END:VCALENDAR\r\n",(folder/"maru.ics").read_bytes())
            self.assertIn(folder.name,(folder/"maru.txt").read_text())
            self.assertEqual((folder.stat().st_mode & 0o077),0)
        self.assertFalse(self.urls)


if __name__ == "__main__":
    unittest.main()
