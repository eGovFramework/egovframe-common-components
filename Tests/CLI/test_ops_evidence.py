import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import ops_evidence as ops


class OperationsEvidence(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bin = self.root/'bin'
        self.bin.mkdir()
        paths = patch.multiple(ops, HOME=self.root, BIN=(self.bin,), XPROTECT=self.bin/'xprotect',
                               APP_DIRS=(self.root/'Applications',), TIME_MACHINE=self.root/'preferences.plist')
        paths.start()
        self.addCleanup(paths.stop)
        runner = patch.object(subprocess, 'run', side_effect=self.local)
        self.run = runner.start()
        self.addCleanup(runner.stop)
        self.names = b''
        self.status = b'{}'
        self.auto = b'true'
        self.destination = b'dictionary'
        self.service = None

    def local(self, args, **kwargs):
        self.assertIs(kwargs['stderr'], subprocess.DEVNULL)
        self.assertIs(kwargs['stdin'], subprocess.DEVNULL)
        self.assertGreater(kwargs['timeout'], 0)
        if args == ('/bin/ps', '-A', '-o', 'ucomm='):
            raw = self.names
        elif args == (str(ops.XPROTECT), 'status', '--json'):
            raw = self.status
        elif args == ('/usr/bin/plutil', '-extract', 'AutoBackup', 'raw', '-expect', 'bool', '-o', '-', str(ops.TIME_MACHINE)):
            raw = self.auto
        elif args == ('/usr/bin/plutil', '-type', 'Destinations.0', str(ops.TIME_MACHINE)):
            raw = self.destination
        elif args[:2] == ('/bin/launchctl', 'print'):
            self.assertIs(kwargs['stdout'], subprocess.DEVNULL)
            return subprocess.CompletedProcess(args, int(args[2] != self.service))
        else:
            self.fail('허용하지 않은 명령 실행')
        return subprocess.CompletedProcess(args, 0, raw)

    def executable(self, name):
        path = self.bin/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        path.chmod(0o700)

    def check(self, key, product):
        return ops.inspect([key], {key: product})[key]

    def test_installation_is_not_activity(self):
        for key, binaries in {
            'backup': {'restic': 'restic', 'borg': 'borg'},
            'security': {'clamav': 'clamscan'},
            'logs': {'loki': 'loki', 'elastic': 'filebeat', 'fluent-bit': 'fluent-bit', 'vector': 'vector'},
            'remote': {'ssh': 'ssh', 'tailscale': 'tailscale', 'wireguard': 'wg'},
            'deploy': {'github-actions': 'gh', 'jenkins': 'jenkins-lts', 'argo': 'argocd'},
            'cert': {'certbot': 'certbot', 'caddy': 'caddy', 'acme': 'acme.sh', 'lego': 'lego'},
        }.items():
            for product, name in binaries.items():
                with self.subTest(product=product):
                    self.executable(name)
                    state, detail = self.check(key, product)
                    self.assertEqual(state, 'unknown')
                    self.assertIn('실행 미확인', detail)
                    self.assertNotIn(str(self.root), detail)

    def test_app_bundle_must_contain_an_executable(self):
        app = ops.APP_DIRS[0]/'WireGuard.app/Contents/MacOS/WireGuard'
        app.parent.mkdir(parents=True)
        app.touch()
        self.assertEqual(self.check('remote', 'wireguard')[0], 'missing')
        self.executable(app)
        self.assertIn('Mac 앱 확인', self.check('remote', 'wireguard')[1])

    def test_auto_prefers_activity_but_choice_never_falls_back(self):
        self.executable('restic')
        self.names = b'borg\nfilebeat\nssh-agent\nRunner.Listener\ncaddy\nsecret@example.invalid\n'
        rows = ops.inspect(['backup', 'logs', 'remote', 'deploy', 'cert'])
        self.run.assert_called_once()
        for key, label in [('backup', 'Borg'), ('logs', 'Elastic'), ('deploy', 'GitHub Actions'), ('cert', 'Caddy')]:
            self.assertEqual(rows[key][0], 'ready')
            self.assertIn(label, rows[key][1])
        self.assertIn('백업 완료 미확인', rows['backup'][1])
        self.assertNotEqual(rows['remote'][0], 'ready')
        self.assertNotIn('example.invalid', str(rows))
        self.assertEqual(self.check('backup', 'restic')[0], 'unknown')
        self.assertEqual(self.check('logs', 'loki')[0], 'missing')

    def test_alloy_analyzer_does_not_count_as_a_log_collector(self):
        self.names = b'alloy\n'
        self.executable('alloy')
        self.assertEqual(self.check('logs', 'alloy')[0], 'unknown')
        (self.bin/'alloy').unlink()
        self.executable('grafana-alloy/bin/alloy')
        (self.bin/'alloy').symlink_to('grafana-alloy/bin/alloy')
        state,detail = self.check('logs', 'alloy')
        self.assertEqual(state, 'ready')
        self.assertIn('전송 미확인', detail)

    def test_time_machine_needs_enabled_setting_and_registered_target(self):
        self.executable('tmutil')
        self.assertEqual(self.check('backup', 'time-machine')[0], 'unconfigured')
        ops.TIME_MACHINE.touch()
        self.auto = b'false'
        self.assertEqual(self.check('backup', 'time-machine')[0], 'different')
        self.auto = b'true'
        self.destination = b''
        self.assertEqual(self.check('backup', 'time-machine')[0], 'unknown')
        self.destination = b'dictionary'
        state, detail = self.check('backup', 'time-machine')
        self.assertEqual(state, 'ready')
        self.assertIn('백업 완료 미확인', detail)

    def test_xprotect_requires_boolean_scan_settings(self):
        self.executable('xprotect')
        for value, expected in [(1, 'unknown'), (False, 'different'), (True, 'ready')]:
            self.status = json.dumps(dict(xprotect_launch_scans=True, xprotect_background_scans=value,
                                          extra='sensitive-data')).encode()
            state, detail = self.check('security', 'xprotect')
            self.assertEqual(state, expected)
            self.assertNotIn('sensitive-data', detail)
        self.status = b'not-json'
        self.assertEqual(self.check('security', 'xprotect')[0], 'unknown')

    def test_jvm_process_alone_is_not_a_deployment_service(self):
        self.names = b'java'
        self.executable('jenkins-lts')
        self.assertEqual(self.check('deploy', 'jenkins')[0], 'unknown')
        self.service = 'system/homebrew.mxcl.jenkins-lts'
        state, detail = self.check('deploy', 'jenkins')
        self.assertEqual(state, 'ready')
        self.assertIn('실행 미확인', detail)

    def test_rejects_untrusted_choice_before_probing(self):
        for product in ('ssh', '../secret'):
            with self.assertRaisesRegex(ValueError, '제품 선택'):
                self.check('security', product)
        self.run.assert_not_called()

    def test_timeouts_do_not_disclose_errors_or_block_other_checks(self):
        self.executable('xprotect')
        self.run.side_effect = subprocess.TimeoutExpired('private', 2)
        rows = ops.inspect(['security', 'logs'], {'security': 'xprotect', 'logs': 'loki'})
        self.assertEqual(rows['security'][0], 'unknown')
        self.assertNotIn('private', str(rows))
        self.assertEqual(rows['logs'][0], 'missing')
