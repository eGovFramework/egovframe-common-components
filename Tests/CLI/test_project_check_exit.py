import json
import os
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

    def python_project(self):
        self.project = self.home/'Developer/si/python tests'
        self.project.mkdir()
        return self.project

    def run_python(self, expected):
        inspection = self.invoke(self.project)
        self.assertEqual(inspection.returncode, 0, inspection.stderr)
        item, = json.loads(inspection.stdout)['commands']
        result = self.invoke('run', self.project, item['id'], '--approve', item['token'])
        self.assertEqual(result.returncode, 0 if expected==0 else 2, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout)['code'], expected)
        return item

    def test_fresh_approval_reads_source_instead_of_matching_timestamp_cache(self):
        folder = self.python_project()
        test = folder/'test_code.py'
        test.write_text('import unittest, helper\nclass Case(unittest.TestCase):\n'
                        '    def test_value(self): self.assertEqual(helper.value, 1)\n')
        helper = folder/'helper.py'
        helper.write_text('value = 1\n')
        previous = helper.stat()
        # Seed a real cache independently of the launcher, which may suppress writes.
        subprocess.run(['python3','-m','py_compile',test.name,helper.name],cwd=folder,
                       env={'HOME':str(self.home),'PATH':'/usr/bin:/bin'},check=True)
        old = self.run_python(0)
        helper.write_text('value = 2\n')
        os.utime(helper, ns=(previous.st_atime_ns,previous.st_mtime_ns))
        denied = self.invoke('run',folder,old['id'],'--approve',old['token'])
        self.assertEqual(denied.returncode,1)
        self.run_python(1)

    def test_suffix_only_and_empty_discovery_never_pass_vacuously(self):
        folder = self.python_project()
        test = folder/'math_test.py'
        (folder/'__init__.py').touch()
        test.write_text('import unittest\nclass Case(unittest.TestCase):\n'
                        '    def test_math(self): self.fail("not yet")\n')
        self.run_python(1)
        test.write_text('import unittest\n')
        self.run_python(5)

    def test_root_and_tests_run_once_even_with_the_same_module_name(self):
        folder = self.python_project()
        tests = folder/'tests'
        tests.mkdir()
        for base, marker, fail in ((folder,'root',True),(tests,'nested',False)):
            (base/'test_check_test.py').write_text(
                'import unittest\nclass Case(unittest.TestCase):\n'
                '    def test_check(self):\n'
                f'        with open("seen","a") as stream: stream.write("{marker}\\n")\n'
                f'        self.assertFalse({fail})\n')
        for package in (False,True):
            with self.subTest(package=package):
                if package:
                    (tests/'__init__.py').touch()
                self.run_python(1)
                self.assertCountEqual((folder/'seen').read_text().splitlines(),['root','nested'])
                (folder/'seen').unlink()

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
