from datetime import date
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import antivirus as av
import ax_security


class ScannerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        ctx = patch.multiple(av, ROOT=root, REPORTS=root/"reports", TARGET=root/"downloads",
                             DB=root/"db", PLIST=root/"agent.plist")
        ctx.start()
        self.addCleanup(ctx.stop)
        supply = patch.object(ax_security, "ROOT", root/"supply")
        supply.start()
        self.addCleanup(supply.stop)

    def test_period_and_recent_scan_results(self):
        av.REPORTS.mkdir()
        day = date(2024, 2, 29)
        titles = ("12개 검사 · 탐지 없음", "탐지 또는 검사 한도 초과 · 상세 보고서 확인",
                  "검사한 파일 없음", "오류 또는 일부 검사 미완료")
        for index, title in enumerate(titles):
            notice = "서명 갱신 실패" if index == 0 else "갱신 완료"
            (av.REPORTS/f"20240229-{index}.txt").write_text(f"수동 검사\n{title}\n{notice}\n")
        extra = av.REPORTS/"20240229-extra.txt"
        for title in (None, "0개 검사 · 탐지 없음", "탐지 여부 확인 불가"):
            with self.subTest(title=title):
                if title is not None:
                    extra.write_text(f"수동 검사\n{title}\n갱신 완료\n")
                text = ax_security.markdown(ax_security.summary_between(day, day))
                partial = 1 if title is None else 2
                self.assertIn("- 탐지 없음 1회 · 대상 없음 1회", text)
                self.assertIn(f"- 탐지 또는 한도 초과 1회 · 미완료 {partial}회 · 갱신 실패 1회", text)
                self.assertIn(f"최근 {3+partial}건 · 탐지 없음 1 · 탐지 또는 한도 초과 1", text)
                self.assertIn(f"대상 없음 1 · 미완료 {partial} · 갱신 실패 1", text)

    def test_period_includes_both_endpoints_but_not_adjacent_reports(self):
        av.REPORTS.mkdir()
        for stamp in ("20240227", "20240228", "20240301", "20240302"):
            title = "1개 검사 · 탐지 없음" if stamp in ("20240228", "20240301") else "검사한 파일 없음"
            (av.REPORTS/f"{stamp}-scan.txt").write_text(f"수동 검사\n{title}\n갱신 완료\n")
        start, end = date(2024, 2, 28), date(2024, 3, 1)
        text = ax_security.markdown(ax_security.summary_between(start, end))
        self.assertIn("- 탐지 없음 2회 · 대상 없음 0회", text)
        empty = date(2024, 2, 29)
        text = ax_security.markdown(ax_security.summary_between(empty, empty))
        self.assertIn("- 탐지 없음 0회 · 대상 없음 0회", text)
        self.assertIn("- 탐지 또는 한도 초과 0회 · 미완료 0회 · 갱신 실패 0회", text)
        self.assertIn("최근 4건 · 탐지 없음 2", text)
        self.assertIn("대상 없음 2 · 미완료 0 · 갱신 실패 0", text)

    def test_recent_history_filters_dates_before_selecting_thirty(self):
        av.REPORTS.mkdir()
        for name in ("20240229-sample.txt","20240301-120000-000001.txt"):
            (av.REPORTS/name).write_text("수동 검사\n1개 검사 · 탐지 없음\n갱신 완료\n")
        for name in ["20250229-{}.txt".format(i) for i in range(32)] + ["20240302x.txt","invalid.txt"]:
            (av.REPORTS/name).write_text("수동 검사\n탐지 또는 검사 한도 초과\n갱신 실패\n")
        with patch.object(av,"active",return_value=False):
            state = av.status()
        self.assertEqual([Path(r["path"]).name for r in state["reports"]],
                         ["20240301-120000-000001.txt","20240229-sample.txt"])
        self.assertIn("최근 2건 · 탐지 없음 2 · 탐지 또는 한도 초과 0", state["health"])

    def test_damaged_update_log_keeps_status_and_valid_cooldown(self):
        av.REPORTS.mkdir()
        (av.REPORTS/"20240229-sample.txt").write_text("수동 검사\n1개 검사 · 탐지 없음\n갱신 완료\n")
        log = av.ROOT/"update.log"
        log.write_bytes(b"\xff\ncool-down until after: 2099-02-30 10:00:00\n")
        with patch.object(av,"active",return_value=False):
            state = av.status()
            self.assertIn("update.log", state["notice"])
            self.assertIn("1개 검사", state["reports"][0]["title"])
            self.assertNotIn("요청 제한", state["notice"])
            log.write_bytes(log.read_bytes()+b"cool-down until after: 2099-12-21 22:15:03\n")
            self.assertIn("2099-12-21 22:15:03", av.status()["notice"])
            with patch.object(av,"call") as call, self.assertRaisesRegex(ValueError,"요청 제한"):
                av.update()
            call.assert_not_called()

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
