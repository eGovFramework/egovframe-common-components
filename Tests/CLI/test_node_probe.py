import fcntl
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
import uuid


@unittest.skipUnless(sys.platform == 'darwin' and os.getuid() != 0, 'macOS 일반 계정에서만 실행')
class NodeProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        cls.helper = Path(build.name) / 'MaruNodeProbe'
        source = Path(__file__).resolve().parents[2] / 'Sources/Helpers/NodeProbe.swift'
        subprocess.run(['/usr/bin/swiftc', '-swift-version', '5', '-parse-as-library', '-D', 'NODE_PROBE_TEST',
                        source, '-o', cls.helper], check=True)

    def setUp(self):
        fixture = tempfile.TemporaryDirectory()
        self.addCleanup(fixture.cleanup)
        self.root = Path(fixture.name).resolve()
        self.parent = self.root / 'Library/Application Support/MARU WorkBench Node'
        self.state = self.parent / 'state'
        self.state.mkdir(parents=True)
        for folder in (self.root / 'Library', self.parent.parent, self.parent, self.state):
            folder.chmod(0o755)
        self.recovery = self.parent / 'recovery'
        self.recovery.write_text('e18286fd-f73f-444b-b23a-da3d21762125\n')
        self.recovery.chmod(0o644)
        self.budget = self.state / 'budget.json'
        self.report = self.state / 'report.json'

    def invoke(self, *args, code=0):
        result = subprocess.run([self.helper, *args], capture_output=True, cwd=self.root, timeout=5,
                                env={'HOME': str(self.root / 'unused'), 'PATH': ''}, umask=0o077)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertNotIn(str(self.root).encode(), result.stderr)
        return result.stdout

    def run_at(self, now, fault='none', code=0):
        self.assertEqual(self.invoke('--fixture', self.root, str(now), fault, code=code), b'')

    def test_local_sample_and_published_heartbeat_do_not_assert_workload_health(self):
        sample = json.loads(self.invoke('--sample'))
        self.assertFalse(any(self.state.iterdir()))
        self.invoke('--sample', self.root, code=64)
        self.run_at(1000)
        report = json.loads(self.report.read_bytes())
        self.assertEqual(stat.S_IMODE(self.report.stat().st_mode), 0o644)
        self.assertEqual(report['observed'], 1000)
        self.assertEqual(report['boot'], sample['boot'])
        self.assertFalse((self.root / 'unused').exists())
        for result in (sample, report):
            self.assertEqual(set(result), {'version', 'observed', 'freeBytes', 'uptime', 'load', 'pressure',
                                           'boot', 'status', 'scope', 'workload'})
            self.assertEqual((result['version'], result['scope'], result['workload']), (1, 'heartbeat', 'unknown'))
            self.assertGreater(result['observed'], 0)
            self.assertEqual(str(uuid.UUID(result['boot'])), result['boot'].lower())
            for key in ('freeBytes', 'uptime', 'load'):
                self.assertGreaterEqual(result[key], 0)
            self.assertIn(result['pressure'], ('normal', 'warning', 'critical', 'unknown'))
            self.assertIn(result['status'], ('ok', 'warning'))
            if result['pressure'] != 'normal':
                self.assertEqual(result['status'], 'warning')

    def test_crash_reservations_survive_launches_and_admin_reset_cannot_skip_cooldown(self):
        self.run_at(900)
        last = self.report.read_bytes()
        for start, blocked in ((1000, 1029), (1030, 1149), (1150, 1449)):
            self.run_at(start, 'crash', 73)
            self.assertEqual(stat.S_IMODE(self.budget.stat().st_mode), 0o600)
            self.run_at(blocked, code=75)
        self.run_at(1450, 'interrupt', 73)
        self.run_at(2050, code=78)
        self.assertEqual(self.report.read_bytes(), last)
        self.recovery.write_text('7727c411-f9d9-422c-a011-fd06798f9937\n')
        self.run_at(2049, code=75)
        with self.report.open('rb') as reader:
            self.run_at(2050)
            self.assertEqual(reader.read(), last)
        self.assertEqual(json.loads(self.report.read_bytes())['observed'], 2050)
        self.assertEqual(list(self.state.iterdir()), [self.report])

    def test_restored_clock_and_expired_window_do_not_consume_phantom_retries(self):
        self.run_at(1000, 'crash', 73)
        self.run_at(999, code=75)
        self.run_at(1601, 'crash', 73)
        self.run_at(1631)
        self.run_at(1661, 'crash', 73)
        self.run_at(1691)
        self.assertEqual(json.loads(self.report.read_bytes())['observed'], 1691)

    def test_busy_writer_and_corrupt_state_do_not_publish_or_reset(self):
        fd = os.open(self.state, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.run_at(1000, code=75)
            self.assertFalse(any(self.state.iterdir()))
        finally:
            os.close(fd)
        for invalid in (b'{', b'{"version":2}', b'x' * 1025):
            self.budget.write_bytes(invalid)
            self.budget.chmod(0o600)
            self.run_at(1000, code=65)
            self.assertEqual(self.budget.read_bytes(), invalid)
            self.assertFalse(self.report.exists())

    def test_rejects_unsafe_ancestor_state_and_control(self):
        for folder in (self.root / 'Library', self.parent.parent, self.parent, self.state):
            folder.chmod(0o775)
            self.run_at(1000, code=77)
            folder.chmod(0o755)
        for path in (self.parent.parent, self.state, self.recovery):
            real = path.rename(path.with_name('real'))
            path.symlink_to(real)
            self.run_at(1000, code=77)
            path.unlink()
            real.rename(path)
        self.recovery.chmod(0o666)
        self.run_at(1000, code=77)
        self.assertFalse(any(self.state.iterdir()))

    def test_symlinks_and_extra_hardlinks_never_redirect_publication(self):
        target = self.root / 'private'
        target.write_bytes(b'unchanged')
        target.chmod(0o644)
        for name in (self.budget, self.state / '.probe.pending', self.report):
            for link in (os.symlink, os.link):
                link(target, name)
                self.run_at(1000, code=77)
                self.assertTrue(name.samefile(target))
                name.unlink()
                self.budget.unlink(missing_ok=True)
        self.assertEqual(target.read_bytes(), b'unchanged')
