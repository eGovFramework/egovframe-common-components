import json
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class ProjectCheckExitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        bundle = tempfile.TemporaryDirectory()
        cls.addClassCleanup(bundle.cleanup)
        cls.resources = Path(bundle.name).resolve()/'Contents/Resources'
        # Resolve sibling imports, subpackages and policy exactly as in the app bundle.
        shutil.copytree(ROOT/'Sources/CLI', cls.resources, ignore=shutil.ignore_patterns('__pycache__'))
        shutil.copy2(ROOT/'Resources/Policies/maru-studio-v1.json', cls.resources)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.project = self.home/'Developer/si/app'
        self.project.mkdir(parents=True)
        (self.project/'pom.xml').write_text('<project/>')
        self.wrapper = self.project/'mvnw'
        self.wrapper.write_text('#!/bin/sh\necho PRIVATE\necho PRIVATE >&2\n'
                                'if [ "$1" = test ]; then exit 7; fi\nexit 0\n')
        self.wrapper.chmod(0o700)

    def invoke(self, *args, shorten_timeout=False):
        command = [self.resources/'maru', 'project-check']
        if shorten_timeout:
            # Shorten only the approved child's wait, keeping the real kill and reap path.
            command = [sys.executable, '-I', '-B', '-c', '''
import runpy, subprocess, sys
wait = subprocess.Popen.wait
def short_wait(self, timeout=None):
    return wait(self, timeout=0 if timeout == 300 else timeout)
subprocess.Popen.wait = short_wait
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name='__main__')
''', self.resources/'project_check.py']
        return subprocess.run([*command, *args], cwd=self.home, capture_output=True,
                              text=True, timeout=10, env={'HOME':str(self.home), 'PATH':'/usr/bin:/bin'})

    def commands(self):
        inspection = self.invoke(self.project)
        self.assertEqual(inspection.returncode, 0, inspection.stdout + inspection.stderr)
        return {item['argv'][-1]:item for item in json.loads(inspection.stdout)['commands']}

    def test_shell_status_is_separate_from_child_code(self):
        commands = self.commands()
        for action, expected, status, code in [('package', 0, '성공', 0), ('test', 2, '실패', 7)]:
            with self.subTest(action=action):
                item = commands[action]
                result = self.invoke('run', self.project, item['id'], '--approve', item['token'])
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertNotIn('PRIVATE', result.stdout + result.stderr)
                receipt = json.loads(result.stdout)
                self.assertEqual((receipt['status'], receipt['code']), (status, code))
                self.assertEqual(receipt['command'], item['command'])
                self.assertGreaterEqual(receipt['seconds'], 0)

    def test_invalid_approval_stays_an_execution_error(self):
        item = self.commands()['test']
        denied = self.invoke('run', self.project, item['id'], '--approve', 'invalid')
        self.assertEqual(denied.returncode, 1)
        self.assertIn('승인', denied.stdout)

    def test_timeout_reports_signal_and_fails_shell(self):
        self.wrapper.write_text('#!/bin/sh\nexec /bin/sleep 3\n')
        item = self.commands()['test']
        result = self.invoke('run', self.project, item['id'], '--approve', item['token'], shorten_timeout=True)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        receipt = json.loads(result.stdout)
        self.assertIn('시간 초과', receipt['status'])
        self.assertEqual(receipt['code'], -signal.SIGKILL)
