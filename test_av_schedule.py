import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import antivirus as av


def result(code=0, stdout='', stderr=''):
    return subprocess.CompletedProcess([], code, stdout, stderr)


class ScheduleTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        root = home / 'Library' / 'MARU'
        ctx = patch.multiple(av, HOME=home, ROOT=root, BIN=home/'bin', APP=home/'MaruWorkbench',
                             PLIST=home/'LaunchAgents'/f'{av.LABEL}.plist', TARGET=home/'Downloads',
                             DB=root/'db', REPORTS=root/'reports')
        ctx.start()
        self.addCleanup(ctx.stop)
        for directory in (av.PLIST.parent, av.TARGET, av.DB, av.BIN):
            directory.mkdir(parents=True)
        for tool in (av.APP, av.BIN/'clamscan', av.BIN/'freshclam'):
            tool.touch(mode=0o700)
        (av.DB/'daily.cvd').touch()
        self.running = False
        self.fail_next = False
        self.events = []
        calls = patch.object(av, 'call', side_effect=self.launchctl)
        self.call = calls.start()
        self.addCleanup(calls.stop)
        update = patch.object(av, 'update', return_value='갱신 완료')
        update.start()
        self.addCleanup(update.stop)

    def launchctl(self, tool, action, *_):
        self.assertEqual(tool, '/bin/launchctl')
        if action == 'print':
            if not self.running:
                return result(113)
            return result(stdout=f'path = {av.PLIST}\nprogram = {av.APP}\narguments = {{\n\t--weekly-scan\n}}')
        self.events.append(action)
        self.assertTrue(av.PLIST.exists())
        if action == 'bootstrap' and self.fail_next:
            self.fail_next = False
            return result(5, stderr='registration failed')
        self.running = action == 'bootstrap'
        return result()

    def test_legacy_to_daily_then_sunday_and_disable(self):
        legacy = dict(Label=av.LABEL, ProgramArguments=[str(av.APP), '--weekly-scan'],
                      StartCalendarInterval=dict(Weekday=1, Hour=9, Minute=0),
                      ProcessType='Background', LowPriorityIO=True, LimitLoadToSessionType='Aqua')
        av.PLIST.write_bytes(plistlib.dumps(legacy))
        self.running = True
        self.assertEqual(av.status()['schedule'], dict(weekday=1, hour=9, minute=0, quarantine=False, notify=False))
        av.main(['enable', '-1', '21', '07', '1', '0'])
        self.assertEqual(self.events, ['bootout', 'bootstrap'])
        self.assertEqual(plistlib.loads(av.PLIST.read_bytes())['StartCalendarInterval'], {'Hour':21, 'Minute':7})
        self.assertTrue(av.status()['schedule']['quarantine'])
        av.main(['enable', '0', '0', '59', '0', '1'])
        self.assertEqual(plistlib.loads(av.PLIST.read_bytes())['StartCalendarInterval'], {'Weekday':0, 'Hour':0, 'Minute':59})
        self.assertTrue(av.status()['schedule']['notify'])
        av.main(['disable'])
        self.assertFalse(av.PLIST.exists())
        self.assertFalse(av.status()['active'])
        self.assertFalse(av.status()['schedule']['notify'])

    def test_failed_replacement_restores_running_legacy_job(self):
        av.main(['enable'])
        previous = av.PLIST.read_bytes()
        self.fail_next = True
        with self.assertRaisesRegex(ValueError, 'registration failed'):
            av.main(['enable', '6', '21', '20', '1', '1'])
        self.assertEqual(av.PLIST.read_bytes(), previous)
        self.assertTrue(self.running)
        self.assertEqual(self.events[-3:], ['bootout', 'bootstrap', 'bootstrap'])

    def test_failed_first_registration_and_symlink_leave_no_owned_schedule(self):
        self.fail_next = True
        with self.assertRaisesRegex(ValueError, 'registration failed'):
            av.schedule(True)
        self.assertFalse(av.PLIST.exists())
        external = av.HOME/'foreign'
        external.write_bytes(b'untouched')
        av.PLIST.symlink_to(external)
        for enable in (False, True):
            with self.assertRaises(ValueError):
                av.schedule(enable)
        self.assertTrue(av.PLIST.is_symlink())
        self.assertEqual(external.read_bytes(), b'untouched')

    def test_notifications_for_clean_and_incomplete_scans_are_opt_in(self):
        clean = result(stdout='Scanned files: 1\nInfected files: 0\n')
        av.schedule(True)
        self.call.side_effect = [clean]
        self.assertEqual(av.scan(True), 0)
        self.call.side_effect = self.launchctl
        av.schedule(True, av.options(notify=1))
        self.call.side_effect = [clean, result(), result(2), result()]
        self.assertEqual(av.scan(True), 0)
        self.assertIn('탐지 없음', self.call.call_args.args[-1])
        self.assertEqual(av.scan(True), 2)
        self.assertIn('미완료', self.call.call_args.args[-1])

    def test_invalid_options_and_foreign_jobs_never_booted_out(self):
        for bad in ('-2 1 0 0 0', '7 1 0 0 0', '1 24 1 0 0', '1 0 60 0 0', '1 0 0 2 0', '1 0 0 0 -1'):
            with self.assertRaises(ValueError):
                av.main(['enable'] + bad.split())
        self.call.assert_not_called()
        av.schedule(True)
        self.call.side_effect = [result(stdout='path = /other\nprogram = /other')]
        with self.assertRaises(ValueError):
            av.schedule(False)
        self.assertTrue(av.PLIST.is_file())
        av.PLIST.chmod(0o666)
        with self.assertRaises(ValueError):
            av.schedule(False)
        self.assertEqual(self.events, ['bootstrap'])

    def sample(self):
        path = av.TARGET/'파일 with spaces.txt'
        path.write_bytes(b'harmless fixture')
        return path

    def hit(self, path, signature='Test.Signature'):
        return f'{path}: {signature} FOUND\nScanned files: 1\nInfected files: 1\n'

    def test_weekly_only_rechecks_and_restores_without_overwrite(self):
        path = self.sample()
        av.schedule(True, av.options(-1, 4, 0, 1, 1))
        def scanner(tool, *args, **kwargs):
            if str(tool) == '/usr/bin/osascript':
                self.assertIn('격리 1개', args[-1])
                return result()
            if args[-1] == '-':
                self.assertEqual(kwargs['stdin'].read(), b'harmless fixture')
                return result(1, 'stdin: Test.Signature FOUND\n')
            return result(1, self.hit(path))
        self.call.side_effect = scanner
        self.assertEqual(av.scan(), 1)
        self.assertTrue(path.exists())
        self.assertEqual(av.scan(True), 1)
        self.assertFalse(path.exists())
        self.assertEqual(sum(c.args[0] == '/usr/bin/osascript' for c in self.call.call_args_list), 1)
        self.call.side_effect = self.launchctl
        record, = av.status()['quarantined']
        path.write_bytes(b'new')
        with self.assertRaisesRegex(ValueError, '다른 파일'):
            av.restore(record['id'])
        self.assertEqual(path.read_bytes(), b'new')
        path.unlink()
        av.main(['restore', record['id']])
        self.assertEqual(path.read_bytes(), b'harmless fixture')
        self.assertEqual(av.quarantined(), [])

    def test_heuristics_errors_traversal_and_links_are_not_moved(self):
        path = self.sample()
        link = av.TARGET/'alias'
        link.symlink_to(path)
        outside = av.HOME/'outside'
        outside.mkdir()
        redirected = av.TARGET/'redirected'
        redirected.symlink_to(outside)
        (outside/'test').touch()
        for signature in ('Heuristics.Limits.Exceeded.MaxFileSize', 'Heuristics.Phishing.Email', 'PUA.Tool'):
            av.quarantine(self.hit(path, signature))
        for candidate in (link, redirected/'test', outside/'test', av.TARGET/'..'/'outside'/'test'):
            av.quarantine(self.hit(candidate))
        av.quarantine(self.hit(path) + 'Total errors: 1\n')
        self.call.assert_not_called()
        self.call.side_effect = [result(0), result(1, 'stdin: Different.Signature FOUND')]
        for _ in range(2):
            av.quarantine(self.hit(path))
        self.assertEqual(path.read_bytes(), b'harmless fixture')
        self.assertEqual(av.quarantined(), [])

    def test_tampered_restore_path_rejected(self):
        path = self.sample()
        self.call.side_effect = [result(1, 'stdin: Test.Signature FOUND')]
        av.quarantine(self.hit(path))
        record, = av.quarantined()
        folder = av.ROOT/'quarantine'/record['id']
        record['path'] = str(av.TARGET/'..'/'outside')
        (folder/'record.json').write_text(json.dumps(record))
        for key in ('../other', record['id']):
            with self.assertRaises(ValueError):
                av.restore(key)
        self.assertTrue((folder/'payload').exists())
        self.assertFalse((av.HOME/'outside').exists())


if __name__ == '__main__':
    unittest.main()
