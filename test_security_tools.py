import unittest
from unittest.mock import patch
import antivirus as av


class ToolChecks(unittest.TestCase):
    def test_local_status(self):
        status = '{"xprotect_launch_scans": true, "xprotect_background_scans": true}'
        def probe(tool, command, *args):
            return {"status":status, "version":'{"xprotect_bundle_version":"5380"}'}.get(command,"ClamAV 1.5.5/28218/date")
        with patch.object(av, "probe", side_effect=probe), patch.object(av,"restriction",return_value=""):
            rows = av.tool_rows()
        self.assertEqual(len(rows),3)
        self.assertIn("5380",rows[0][1])
        self.assertIn("28218",rows[1][1])
        self.assertIn("실행 확인",rows[2][1])

    def test_missing_and_disabled(self):
        def probe(tool, command, *args):
            if command == "status":
                return '{"xprotect_launch_scans": false, "xprotect_background_scans": true}'
            return "ClamAV 1.5.5" if tool == av.BIN/"clamscan" else ""
        with patch.object(av,"probe",side_effect=probe), patch.object(av,"restriction",return_value=""):
            rows = av.tool_rows()
        self.assertIn("비활성",rows[0][1])
        self.assertIn("불가",rows[1][1])
        self.assertIn("불가",rows[2][1])

    def test_timeout(self):
        with patch.object(av,"call",side_effect=av.subprocess.TimeoutExpired("tool",3)):
            self.assertEqual(av.probe("tool"),"")

    def test_saved_update_is_separate_from_local_version(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        with TemporaryDirectory() as directory, patch.object(av, "ROOT", Path(directory)/"antivirus"), \
                patch.object(av, "xprotect_info", return_value=dict(xprotect_launch_scans=True,
                       xprotect_background_scans=True,xprotect_bundle_version="5380")):
            snapshot = Path(directory)/"xprotect-check.json"
            snapshot.write_text('{"xprotect_update_version":"5381"}')
            self.assertIn("업데이트 필요",av.xprotect_result())
            snapshot.write_text('{"xprotect_update_version":"5377"}')
            self.assertNotIn("업데이트 필요",av.xprotect_result())
            snapshot.write_text('{')
            self.assertIn("5380",av.xprotect_result())
