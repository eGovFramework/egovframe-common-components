import json
import os
from pathlib import Path
import plistlib
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import service_snapshot as probe


class ServiceEvidenceTests(unittest.TestCase):
    def test_missing_or_conflicting_state_is_not_a_failure_or_schedule(self):
        for output in (None, '\tlast exit code = 1\n\t\tstate = running',
                       '\tstate = running\n\tstate = not running\n\tlast exit code = 1'):
            with self.subTest(output=output):
                row = probe.service('task', 'gui', output, 'StartInterval')
                self.assertEqual(row['status'], '미적재·확인 제한')
                self.assertFalse(row['warning'])

    def test_crlf_launchctl_output_preserves_running_and_failure_evidence(self):
        for state, field, status in (
                ('running', 'last exit code = 2', '실행 중'),
                ('running ', 'last exit code = 7', '실행 중'),
                (' \t ', 'last exit code = 7', '미적재·확인 제한'),
                ('not running', 'last exit code = 2', '직전 오류'),
                ('not running', 'last terminating signal = SIGKILL(9)', '직전 오류')):
            with self.subTest(state=state, field=field):
                output = f'\tstate = {state}\r\n\t{field}\r\n\truns = 3\r\n\t\tstate = running\r\n'
                row = probe.service('task', 'gui', output, 'StartInterval')
                self.assertEqual(row['status'], status)
                self.assertEqual(row['warning'], status == '직전 오류')
                self.assertIn('3회', row['detail'])
                self.assertNotIn('\r', row['detail'])

    def test_signal_is_historical_when_running(self):
        evidence = '\tlast terminating signal = SIGKILL(9)\n\t\tenvironment = private'
        running = probe.service('task', 'system', '\tstate = running\n' + evidence, '')
        self.assertFalse(running['warning'])
        self.assertIn('SIGKILL', running['detail'])
        self.assertNotIn('private', running['detail'])
        stopped = probe.service('task', 'system', '\tstate = not running\n' + evidence, 'StartInterval')
        self.assertTrue(stopped['warning'])

    def test_duplicate_gui_registrations_do_not_invent_a_schedule(self):
        with tempfile.TemporaryDirectory() as tmp:
            files = [Path(tmp) / f'{i}.plist' for i in range(2)]
            for path, trigger in zip(files, ('StartInterval', 'RunAtLoad')):
                path.write_bytes(plistlib.dumps({'Label':'job', trigger:1}))
            data = self.probe([[], files[:1], files[1:]])
        row, = data['rows']
        self.assertEqual([r['source'] for r in row['registrations']], ['globalAgent', 'userAgent'])
        self.assertEqual(row['conditions'], [])
        self.assertEqual([row['status'] for row in data['rows']], ['비실행'])
        self.assertIn('중복 등록', data['coverage'])
        self.assertIn('VM 내부는 미확인', data['coverage'])

    def probe(self, files):
        with patch.object(Path, 'iterdir', side_effect=files), \
             patch.object(Path, 'glob', return_value=[]), \
             patch.object(probe, 'identity', return_value='a'*64), \
             patch.object(probe, '_heartbeat', return_value=None), \
             patch.object(probe.shutil, 'which', return_value=None), \
             patch.object(probe, 'command', return_value='\tstate = not running\n\tlast exit code = 0'):
            return probe.snapshot()

    def test_unreadable_registration_and_missing_label_are_not_guessed(self):
        with tempfile.TemporaryDirectory() as tmp:
            files = [Path(tmp) / f'private-{i}.plist' for i in range(4)]
            files[0].write_bytes(plistlib.dumps({'RunAtLoad': True}))
            files[1].write_bytes(b'broken')
            files[2].symlink_to(files[0])
            files[3].write_bytes(plistlib.dumps({'Label': 'task', 'StartInterval': 120,
                                                'UserName': 'private-user', 'Program': 'private-path'}))
            data = self.probe([files, PermissionError(), []])
        self.assertEqual(data['unreadable'], {'system': 3, 'gui': 1})
        self.assertNotIn('private-', json.dumps(data))
        row, = data['rows']
        self.assertEqual(row['conditions'], ['StartInterval'])
        record, = row['registrations']
        self.assertEqual((record['source'], record['account']), ('daemon', 'specified'))
        self.assertRegex(record['owner'], '^[0-9a-f]{64}$')
        self.assertEqual(data['nodeID'], 'a'*64)

    def test_execution_principal_file_owner_and_definition_are_independent(self):
        def daemon(principal='one', uid=0, raw=b'content'):
            return probe._registration('a'*64, 'daemon', uid, {'UserName': principal}, raw)
        first = daemon()
        self.assertNotEqual(first['owner'], daemon('two')['owner'])
        self.assertNotEqual(first['owner'], daemon(uid=1)['owner'])
        changed = daemon(raw=b'other')
        self.assertEqual(first['owner'], changed['owner'])
        self.assertNotEqual(first['definition'], changed['definition'])

    def test_unsanitized_launch_fields_are_not_copied_to_evidence(self):
        row = probe.service('task', 'gui', '\tstate = waiting\n\truns = private-run\n\tlast exit code = private-code', '')
        self.assertNotIn('private-', json.dumps(row))
        self.assertEqual(row['lastResult'], 'unknown')


class SnapshotIdentityTests(unittest.TestCase):
    def test_platform_and_uid_both_bind_the_observer_without_fallback(self):
        def node(uid, byte, result=0):
            def uuid(out, timeout):
                out[0] = byte
                return result
            with patch.object(probe.ctypes, 'CDLL', return_value=SimpleNamespace(gethostuuid=uuid)), \
                 patch.object(probe.os, 'getuid', return_value=uid):
                return probe.identity()
        first = node(501, 1)
        self.assertRegex(first, '^[a-f0-9]{64}$')
        self.assertEqual(first, node(501, 1))
        self.assertNotEqual(first, node(501, 2))
        self.assertNotEqual(first, node(502, 1))
        self.assertEqual(node(501, 0), '')
        self.assertEqual(node(501, 1, -1), '')


class HeartbeatTests(unittest.TestCase):
    report = dict(version=1, observed=1767225600, freeBytes=4096, uptime=300, load=1.2,
                  pressure='normal', boot='01234567-890a-bcde-f123-456789abcdef',
                  status='ok', scope='heartbeat', workload='unknown')

    def test_report_rejects_private_fields_nonfinite_load_and_workload_claims(self):
        self.assertTrue(probe.valid_report(self.report))
        self.assertTrue(probe.valid_report(dict(self.report, load=0)))
        for key, value in (('path', 'private'), ('workload', 'ok'), ('scope', 'all'), ('status', 'healthy'),
                           ('version', True), ('observed', 0), ('uptime', False), ('freeBytes', -1),
                           ('load', float('inf')), ('load', float('nan')), ('load', False),
                           ('pressure', 'safe'), ('boot', 'not-a-uuid')):
            with self.subTest(key=key, value=value):
                self.assertFalse(probe.valid_report(dict(self.report, **{key: value})))

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.library = Path(folder.name) / 'Library'
        self.node = self.library / 'Application Support' / 'MARU WorkBench Node'
        self.state = self.node / 'state'
        self.state.mkdir(parents=True)
        for directory in (self.library, self.node.parent, self.node, self.state):
            directory.chmod(0o755)
        self.path = self.state / 'report.json'
        self.path.write_text(json.dumps(self.report))
        self.path.chmod(0o644)

    def read_report(self, wrong_owner='', boot=report['boot']):
        # Only redirect the starting directory and simulate ownership. All
        # no-follow, descriptor, type, mode and size checks use real temp files.
        names = {}
        real_open, real_stat = os.open, os.fstat

        def fixture_open(name, flags, *, dir_fd):
            if dir_fd is None:
                self.assertEqual(name, '/Library')
                fd = real_open(self.library, flags)
            else:
                fd = real_open(name, flags, dir_fd=dir_fd)
            names[fd] = name
            return fd

        def fixture_stat(fd):
            values = list(real_stat(fd))
            uid = 123 if names[fd] in ('state', 'report.json') else 0
            values[stat.ST_UID] = 999 if names[fd] == wrong_owner else uid
            return os.stat_result(values)

        with patch.object(probe.os, 'open', side_effect=fixture_open), \
             patch.object(probe.os, 'fstat', side_effect=fixture_stat), \
             patch.object(probe.pwd, 'getpwnam', return_value=SimpleNamespace(pw_uid=123)), \
             patch.object(probe, 'boot_session', return_value=boot):
            return probe._heartbeat()

    def test_only_current_boot_and_protected_ancestors_are_accepted(self):
        self.assertEqual(self.read_report(), self.report)
        self.assertIsNone(self.read_report(boot='00000000-0000-0000-0000-000000000001'))
        for component in ('/Library', 'Application Support', self.node.name, 'state', 'report.json'):
            with self.subTest(component=component):
                self.assertIsNone(self.read_report(wrong_owner=component))
        self.state.chmod(0o775)
        self.assertIsNone(self.read_report())
        self.state.chmod(0o755)
        self.path.chmod(0o666)
        self.assertIsNone(self.read_report())

    def test_conflicting_report_fields_cannot_be_overwritten_by_last_value(self):
        self.path.write_text('{"status":"warning",' + json.dumps(self.report)[1:])
        self.assertIsNone(self.read_report())

    def test_oversized_missing_and_aliased_reports_are_not_read(self):
        self.path.write_text(json.dumps(self.report) + ' '*4096)
        self.assertIsNone(self.read_report())
        self.path.write_text(json.dumps(self.report))
        target = self.path.rename(self.state / 'actual')
        self.assertIsNone(self.read_report())
        self.path.symlink_to(target)
        self.assertIsNone(self.read_report())
        self.path.unlink()
        target.rename(self.path)
        state = self.state.rename(self.node / 'actual')
        self.state.symlink_to(state)
        self.assertIsNone(self.read_report())


class InventoryTests(unittest.TestCase):
    def inventory(self, tools, results):
        rows, coverage = [], []
        with patch.object(probe.shutil, 'which', side_effect=tools), \
             patch.object(probe, 'command', side_effect=results):
            probe._inventory(rows, coverage)
        return rows, ' · '.join(coverage)

    def test_missing_failed_and_empty_are_distinct(self):
        rows, coverage = self.inventory([None, 'limactl', 'prlctl'], ['', None])
        self.assertEqual(rows, [])
        self.assertIn('Tart 도구 없음', coverage)
        self.assertIn('Lima 0대', coverage)
        self.assertIn('Parallels 목록 확인 제한', coverage)

    def test_local_records_are_namespaced_and_filtered(self):
        rows, coverage = self.inventory(['tart', 'limactl', 'prlctl'], [
            '[{"Source":"local","Name":"dev","State":"running"},'
            '{"Source":"OCI","Name":"private"}]',
            '{"name":"dev","status":"Stopped","dir":"private"}\n'
            '{"name":"second","status":"Running"}',
            '[{"uuid":"stable","name":"dev","status":"suspended"}]',
        ])
        self.assertEqual({r['id']:r['status'] for r in rows}, {
            'vm/Tart/dev':'실행 중', 'vm/Lima/dev':'중지', 'vm/Lima/second':'실행 중',
            'vm/Parallels/stable':'일시 중단',
        })
        self.assertNotIn('private', json.dumps(rows))
        self.assertIn('Lima 2대', coverage)

    def test_conflicts_and_malformed_output_are_not_outages(self):
        rows, coverage = self.inventory(['tart', 'limactl', None], [
            'not JSON', '{"name":"dev","status":"Running"}\n{"name":"dev","status":"Stopped"}',
        ])
        self.assertIn('Tart 목록 확인 제한', coverage)
        self.assertIn('상태 확인 제한', coverage)
        self.assertEqual([(r['status'], r['warning']) for r in rows], [('확인 제한', False)])
