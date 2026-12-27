import json
from pathlib import Path
import plistlib
import tempfile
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
            with patch.object(Path, 'iterdir', side_effect=[[], files[:1], files[1:]]), \
                 patch.object(Path, 'glob', return_value=[]), \
                 patch.object(probe.shutil, 'which', return_value=None), \
                 patch.object(probe, 'command', return_value='\tstate = not running\n\tlast exit code = 0'):
                data = probe.snapshot()
        self.assertEqual([row['status'] for row in data['rows']], ['비실행'])
        self.assertIn('중복 등록', data['coverage'])
        self.assertIn('VM 내부는 미확인', data['coverage'])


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
