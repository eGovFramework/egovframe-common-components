import json
import os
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
                    patch.object(o.network,"HOME",self.root),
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

    def test_check_ignores_existing_temporary_link(self):
        folder = o.ROOT / self.profile
        folder.mkdir(parents=True)
        target = self.root / "keep"
        target.write_text("KEEP")
        link = folder / "state.tmp"
        link.symlink_to(target)
        o.execute(["check", "google", "drive", "pass"])
        self.assertTrue(link.is_symlink())
        self.assertEqual(target.read_text(), "KEEP")
        link.unlink()
        os.link(target, link)
        o.execute(["select", "google"])
        self.assertTrue(link.samefile(target))
        self.assertEqual(target.read_text(), "KEEP")
        state = folder / "state.json"
        self.assertEqual(state.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(o.execute(["status"]))["selected"], "google")
        self.assertIn("Google 1/5", o.execute(["summary"]))

    def test_redirected_directories_cannot_receive_data(self):
        outside = self.root / "outside"
        outside.mkdir()
        folder = o.ROOT / self.profile
        for link in (o.ROOT, folder, folder / "samples"):
            with self.subTest(path=link.name):
                link.symlink_to(outside)
                if link != folder / "samples":
                    with self.assertRaises(ValueError):
                        o.execute(["check", "google", "drive", "pass"])
                with self.assertRaises(ValueError):
                    o.execute(["samples"])
                self.assertEqual(list(outside.iterdir()), [])
                self.assertTrue(link.is_symlink())
                link.unlink()
                link.mkdir()

    def test_linked_state_is_neither_read_nor_replaced(self):
        folder = o.ROOT / self.profile
        folder.mkdir(parents=True)
        state = folder / "state.json"
        target = self.root / "outside"
        data = '{"selected":"proton","checks":{}}'
        target.write_text(data)
        target.chmod(0o600)
        for kind in ("hard", "symbolic", "dangling"):
            with self.subTest(kind=kind):
                if kind == "hard":
                    os.link(target, state)
                else:
                    if kind == "dangling":
                        target.unlink()
                    state.symlink_to(target)
                original = state.lstat().st_ino
                for args in (["status"], ["select", "google"], ["check", "google", "drive", "pass"]):
                    with self.assertRaises(ValueError):
                        o.execute(args)
                self.assertEqual(state.lstat().st_ino, original)
                if kind == "dangling":
                    self.assertFalse(target.exists())
                else:
                    self.assertEqual(target.read_text(), data)
                state.unlink()

    def test_invalid_state_blocks_reads_and_changes_before_any_action(self):
        folder = o.ROOT / self.profile
        folder.mkdir(parents=True)
        state = folder / "state.json"
        invalid = [
            b'{"selected":"outlook","checks":[]}',
            b'{"selected":"outlook","checks":{},"checks":{}}',
            b'{"selected":"PRIVATE","checks":{}}', b'{', b'\xff',
        ]
        for entry in ([], None, {}, {"date": "2024-02-30", "result": "pass"},
                      {"date": "2024-02-29", "result": "PRIVATE"}, {"date": 1, "result": "fail"}):
            invalid.append(json.dumps(dict(selected="outlook", checks={"google.drive": entry})).encode())
        for data in invalid:
            state.write_bytes(data)
            state.chmod(0o600)
            for args in (["status"], ["summary"], ["select", "google"], ["check", "google", "drive", "reset"],
                         ["check", "google", "drive", "pass"], ["open", "mail", "web"]):
                with self.subTest(data=data, args=args):
                    with self.assertRaisesRegex(ValueError, "점검 기록") as caught:
                        o.execute(args)
                    self.assertNotIn("PRIVATE", str(caught.exception))
                    self.assertEqual(state.read_bytes(), data)
        self.assertFalse(self.urls)

    def test_failed_publish_preserves_prior_state_and_removes_temporary_file(self):
        o.execute(["select", "proton"])
        folder = o.ROOT / self.profile
        state = folder / "state.json"
        original = state.read_bytes()
        with patch.object(o.os, "replace", side_effect=OSError("PRIVATE")):
            with self.assertRaises(ValueError) as caught:
                o.execute(["check", "google", "drive", "pass"])
        self.assertNotIn("PRIVATE", str(caught.exception))
        self.assertEqual(state.read_bytes(), original)
        self.assertEqual(list(folder.iterdir()), [state])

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
