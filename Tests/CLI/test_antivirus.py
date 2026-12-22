import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import antivirus as av


class ScannerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        ctx = patch.multiple(av, ROOT=root, REPORTS=root/"reports", TARGET=root/"downloads",
                             DB=root/"db", PLIST=root/"agent.plist")
        ctx.start()
        self.addCleanup(ctx.stop)

    def test_summary(self):
        self.assertIn("없음", av.summary(0, "Scanned files: 0\nInfected files: 0"))
        self.assertIn("미완료", av.summary(2, ""))
        self.assertIn("미완료", av.summary(0, "Scanned files: 1\nInfected files: 0\nTotal errors: 1"))
        self.assertIn("탐지 또는", av.summary(1, "Infected files: 1"))
        self.assertIn("1개 검사", av.summary(0, "Scanned files: 1\nInfected files: 0"))

    def test_cooldown(self):
        (av.ROOT/"update.log").write_text("cool-down until after: 2099-12-21 22:15:03")
        with patch.object(av, "call") as call, self.assertRaisesRegex(ValueError, "요청 제한"):
            av.update()
        call.assert_not_called()

    def test_failures_are_recorded(self):
        with patch.object(av, "update", side_effect=ValueError("offline")):
            self.assertEqual(av.scan(True), 2)
        log = next(av.REPORTS.iterdir()).read_text()
        self.assertIn("갱신 실패", log)
        self.assertIn("미완료", log)

    def test_preserve_foreign_schedule(self):
        av.PLIST.write_bytes(av.plistlib.dumps(dict(Label="other")))
        with self.assertRaises(ValueError):
            av.schedule(False)
        self.assertTrue(av.PLIST.exists())

    def test_read_only(self):
        av.TARGET.mkdir()
        av.DB.mkdir()
        (av.DB/"daily.cvd").touch()
        with patch.object(av, "call") as call:
            call.return_value.returncode = 0
            call.return_value.stdout = "Scanned files: 1\nInfected files: 0"
            call.return_value.stderr = ""
            self.assertEqual(av.scan(), 0)
            args = list(map(str, call.call_args.args))
            self.assertIn("--follow-dir-symlinks=0", args)
            self.assertFalse(any(a.startswith(("--move","--copy","--remove")) for a in args))


if __name__ == "__main__":
    unittest.main()
