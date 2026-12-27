from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from sheet_common import BASE, new_id, SheetError, ticks
import sheet_inspect
import sheet_runs as runs


class EvidenceTests(unittest.TestCase):
    def test_only_a_single_complete_frame_for_this_run_is_evidence(self):
        run_id = new_id()
        counts = dict(passed=1, failed=0, skipped=1)
        final = dict(v=1, kind='final', adapter='python.unittest/1', runId=run_id,
                     scopeComplete=True, total=2, counts=counts)

        def frame(**changes):
            return json.dumps({**final, **changes}).encode() + b'\n'

        raw = frame()
        self.assertEqual(runs._proof(raw, run_id), (counts, True))
        self.assertEqual(runs._proof(frame(scopeComplete=False), run_id), (counts, False))
        for invalid in (raw[:-1], raw + raw, b'\xff\n', raw.replace(b'{', b'{"v":1,', 1),
                        raw.replace(b'"passed":', b'"passed":1,"passed":'), frame(v=True),
                        frame(runId=new_id()), frame(total=1), frame(scopeComplete=1),
                        frame(counts=dict(counts, passed=True)), frame(counts=dict(counts, failed=-1), total=1),
                        frame(total=2**31, counts=dict(counts, passed=2**31 - 1)),
                        frame(total=2.0), frame(adapter='other'), frame(extra=True), b' ' * 4096 + raw):
            with self.subTest(prefix=invalid[:64]):
                self.assertEqual(runs._proof(invalid, run_id), (None, False))

    def test_failure_and_scope_take_precedence_over_exit_labels(self):
        empty = dict(passed=0, failed=0, skipped=0)
        passed = dict(empty, passed=2)
        failed = dict(empty, failed=1)
        for code, counts, complete, expected in (
                (1, None, False, ('failed', 'NONZERO_EXIT')),
                (-signal.SIGTERM, None, False, ('failed', 'NONZERO_EXIT')),
                (0, failed, False, ('failed', 'TEST_FAILED')),
                (5, failed, True, ('failed', 'TEST_FAILED')),
                (0, passed, False, ('unknown', 'SCOPE_INCOMPLETE')),
                (5, None, False, ('unknown', 'FINAL_MISSING')),
                (5, passed, True, ('unknown', 'EVIDENCE_CONFLICT')),
                (5, empty, True, ('unverified', 'NO_TESTS')),
                (0, dict(empty, skipped=3), True, ('unverified', 'ALL_SKIPPED'))):
            with self.subTest(code=code, counts=counts):
                self.assertEqual(runs._result(code, counts, complete), expected)


class RunTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        env = patch.dict(os.environ, HOME=str(self.home), PRIVATE_TEST_KEY='secret-value')
        env.start()
        self.addCleanup(env.stop)
        self.project = self.home / 'Private project'
        self.project.mkdir()
        (self.project / 'pyproject.toml').write_text('[project]\nname = "sample"\nversion = "1.0"\n')
        self.source = self.project / 'test_example.py'
        self.marker = self.home / 'started'
        self.gate = self.home / 'gate'
        self.source.write_text('''import os, sys, time, unittest
from pathlib import Path
class Example(unittest.TestCase):
    def test_example(self):
        with (Path.home() / 'started').open('a') as f: f.write('x')
        print('private-stdout')
        print('private-stderr', file=sys.stderr)
        self.assertNotIn('PRIVATE_TEST_KEY', os.environ)
        self.assertEqual(sys.stdin.read(), '')
        until = time.monotonic() + 6
        while not (Path.home() / 'gate').exists():
            self.assertLess(time.monotonic(), until)
            time.sleep(.01)
''')

    def job(self):
        target = str(self.project), '.'
        current = sheet_inspect.prepare(*target, new_id())
        self.assertEqual(current['readiness'], 'ready', current['checks'])
        plan = dict(selectionId=current['selectionId'], targetRevision=current['targetRevision'], planId=new_id(),
                    adapter='python.unittest/1', evidence=[c['key'] for c in current['checks']],
                    effects=['runsProjectCode', 'mayWriteFiles', 'mayUseNetwork'],
                    approvalTtlSeconds=300, timeoutSeconds=300, **sheet_inspect.command(*target))
        return dict(runId=new_id(), projectId=current['projectId'], moduleId=current['moduleId'],
                    projectPath=target[0], modulePath=target[1], plan=plan, expires=ticks() + 300)

    def wait_for(self, run_id, started=False):
        until = time.monotonic() + 5
        while True:
            view = runs.status(run_id)
            if view['terminationConfirmed']:
                self.assertFalse(started, view)
                return view
            if started and self.marker.exists() and self.marker.stat().st_size:
                return view
            if time.monotonic() >= until:
                self.fail(view)
            time.sleep(.025)

    @contextmanager
    def reserved(self, job):
        with runs._ledger() as db, runs._file(runs._root() / 'supervisor.lock') as lease:
            row, created = runs._reserve(db, job, lease)
            self.assertTrue(created)
            yield db, runs._find(db, row['runId'])

    def test_caller_exits_before_tests_finish_and_private_receipt_survives(self):
        job = self.job()
        runner = f'''import json, sys
sys.path.insert(0, {str(BASE)!r})
import sheet_runs
sheet_runs.submit(json.load(sys.stdin))
'''
        # communicate() must receive EOF without waiting for the test's gate.
        done = subprocess.run([sys.executable, '-I', '-S', '-B', '-c', runner], input=json.dumps(job).encode(),
                              capture_output=True, timeout=4, check=True)
        self.assertEqual((done.stdout, done.stderr), (b'', b''))
        try:
            running = self.wait_for(job['runId'], started=True)
            self.assertEqual(running['phase'], 'running')
            self.assertEqual(runs.status(), running)
            self.assertEqual(runs.submit(job), running)
            with self.assertRaisesRegex(SheetError, 'PLAN_CONSUMED'):
                runs.submit(dict(job, runId=new_id()))
            with self.assertRaisesRegex(SheetError, 'RUN_ID_CONFLICT'):
                runs.submit(dict(job, plan=dict(job['plan'], planId=new_id())))
        finally:
            self.gate.touch()
        view = self.wait_for(job['runId'])
        self.assertEqual((view['outcome'], view['exitCode'], view['counts'], view['scopeComplete']),
                         ('passed', 0, dict(passed=1, failed=0, skipped=0), True))
        self.assertEqual(runs.cancel(job['runId']), view)
        self.assertEqual(runs.latest(job['projectId'], job['moduleId']), job['runId'])
        self.assertIsNone(runs.latest(job['projectId'], new_id()))
        self.assertIsNone(runs.status())
        self.assertEqual(self.marker.read_text(), 'x')
        root = runs._root()
        self.assertEqual(root.stat().st_mode & 0o777, 0o700)
        for path in root.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            data = path.read_bytes()
            for token in (str(self.project), 'private-stdout', 'private-stderr', 'secret-value', 'sheet_unittest.py'):
                self.assertNotIn(token.encode(), data)

    def test_concurrent_distinct_approvals_share_one_slot(self):
        barrier = threading.Barrier(2)

        def submit(job):
            barrier.wait(timeout=3)
            try:
                return None, runs.submit(job)['runId']
            except SheetError as exc:
                return exc.code, exc.run_id

        with ThreadPoolExecutor(max_workers=2) as pool:
            pair = list(pool.map(submit, (self.job(), self.job())))
        try:
            self.assertCountEqual([result[0] for result in pair], [None, 'RUN_BUSY'])
            self.assertEqual(pair[0][1], pair[1][1])
            self.wait_for(pair[0][1], started=True)
        finally:
            self.gate.touch()
        self.assertEqual(self.wait_for(pair[0][1])['outcome'], 'passed')
        self.assertEqual(self.marker.read_text(), 'x')

    def test_expired_approval_never_gets_a_slot(self):
        job = self.job()
        job['expires'] = ticks()
        with self.assertRaisesRegex(SheetError, 'APPROVAL_EXPIRED'):
            runs.submit(job)
        with self.assertRaisesRegex(SheetError, 'RUN_NOT_FOUND'):
            runs.status(job['runId'])
        self.assertIsNone(runs.status())
        self.assertFalse(self.marker.exists())

    def test_wrong_command_or_changed_source_consumes_without_launch(self):
        job = self.job()
        job['plan']['argv'] = ['/bin/sh', '-c', 'touch "$HOME/started"']
        self.assertEqual(self.wait_for(runs.submit(job)['runId'])['reasonCode'], 'TARGET_CHANGED')
        other = self.job()
        self.source.write_text(self.source.read_text() + '\n# changed\n')
        view = self.wait_for(runs.submit(other)['runId'])
        self.assertEqual((view['reasonCode'], view['outcome'], view['startedAt']), ('TARGET_CHANGED', None, None))
        self.assertFalse(self.marker.exists())

    def test_missing_proof_is_not_a_pass_or_zero_tests(self):
        self.source.write_text('import os\nprint("OK", flush=True)\nos._exit(0)\n')
        view = self.wait_for(runs.submit(self.job())['runId'])
        self.assertEqual((view['exitCode'], view['outcome'], view['reasonCode'], view['counts']),
                         (0, 'unknown', 'FINAL_MISSING', None))

    def test_revoke_unclaimed_slot_and_keep_start_uncertainty_until_reboot(self):
        job = self.job()
        with self.reserved(job):
            self.assertEqual(runs.status()['phase'], 'reserved')
        self.assertEqual(runs.status(job['runId'])['reasonCode'], 'RESERVATION_REVOKED')
        other = self.job()
        with self.reserved(other) as (db, row), runs._transaction(db):
            runs._change(db, row, phase='starting')
        lost = runs.cancel(other['runId'])
        self.assertEqual((lost['phase'], lost['reasonCode']), ('unresolved', 'START_UNCERTAIN'))
        with self.assertRaisesRegex(SheetError, 'RUN_BUSY'):
            runs.submit(self.job())
        with patch.object(runs, '_boot', return_value=new_id()):
            ended = runs.status(other['runId'])
        self.assertEqual((ended['terminationConfirmed'], ended['outcome'], ended['reasonCode']),
                         (True, 'unknown', 'EXIT_UNKNOWN'))
        self.assertFalse(self.marker.exists())

    def test_disconnected_supervisor_does_not_signal_a_live_group_by_number(self):
        job = self.job()
        with subprocess.Popen(['/bin/sleep', '5'], start_new_session=True) as child:
            try:
                with self.reserved(job) as (db, row), runs._transaction(db):
                    runs._change(db, row, phase='running', startedAt=runs._ms(), pgid=child.pid)
                self.assertEqual(runs.cancel(job['runId'])['reasonCode'], 'TERMINATION_UNCERTAIN')
                self.assertIsNone(child.poll())
                self.assertFalse(runs.status()['terminationConfirmed'])
            finally:
                child.terminate()
        view = runs.status(job['runId'])
        self.assertEqual((view['outcome'], view['reasonCode'], view['exitCode']), ('unknown', 'EXIT_UNKNOWN', None))
        self.assertIsNone(runs.status())

    def test_cancel_still_owns_group_after_its_leader_exits(self):
        self.source.write_text('''import os, subprocess, sys, unittest
class Example(unittest.TestCase):
    def test_background(self):
        subprocess.Popen([sys.executable, '-I', '-S', '-B', '-c', """
import os, sys, time
from pathlib import Path
until = time.monotonic() + 6
while os.getppid() == int(sys.argv[1]) and time.monotonic() < until:
    time.sleep(.01)
(Path.home() / 'started').write_text('orphan')
time.sleep(5)
""", str(os.getpid())])
''')
        job = self.job()
        run_id = runs.submit(job)['runId']
        self.wait_for(run_id, started=True)
        self.assertEqual(runs.cancel(run_id)['reasonCode'], 'CANCEL_REQUESTED')
        view = self.wait_for(run_id)
        self.assertEqual((view['outcome'], view['reasonCode']), ('stopped', 'USER_STOPPED'))
        self.assertIsNone(runs.status())

    def test_deadline_kills_only_owned_group_and_records_signal_not_exit_code(self):
        job = self.job()
        event = threading.Event()
        event.set()
        with self.reserved(job) as (db, row), subprocess.Popen(['/bin/sleep', '5'], start_new_session=True) as proc:
            read_fd, write_fd = os.pipe()
            os.close(write_fd)
            try:
                with runs._transaction(db):
                    runs._change(db, row, phase='running', pgid=proc.pid, startedAt=runs._ms())
                runs._monitor(db, proc, job['runId'], ticks(), read_fd, event, None)
            finally:
                os.close(read_fd)
                if proc.poll() is None:
                    proc.kill()
        self.assertEqual(proc.returncode, -signal.SIGKILL)
        view = runs.status(job['runId'])
        self.assertEqual((view['outcome'], view['reasonCode'], view['exitCode']), ('timedOut', 'DEADLINE_STOPPED', None))

    def test_thirty_day_retention_excludes_active_slot(self):
        old, live = self.job(), self.job()
        with self.reserved(old):
            view = runs.cancel(old['runId'])
            self.assertEqual(view['reasonCode'], 'CANCELLED_BEFORE_START')
        with self.reserved(live), patch.object(runs, '_ms', return_value=runs._ms() + 31 * 86400000):
            self.assertEqual(runs.status()['runId'], live['runId'])
            with self.assertRaisesRegex(SheetError, 'RUN_NOT_FOUND'):
                runs.status(old['runId'])

    def test_incompatible_or_truncated_store_is_never_recreated(self):
        self.assertIsNone(runs.status())
        store = runs._root() / 'runs.sqlite3'
        db = sqlite3.connect(store)
        try:
            db.execute('PRAGMA user_version=2')
        finally:
            db.close()
        with self.assertRaisesRegex(SheetError, 'SCHEMA_INCOMPATIBLE'):
            runs.submit(self.job())
        store.write_bytes(b'')
        with self.assertRaisesRegex(SheetError, 'STORE_CORRUPT'):
            runs.status()
        self.assertEqual(store.read_bytes(), b'')
        self.assertFalse(self.marker.exists())

    def test_symlinked_ledger_directory_is_not_followed(self):
        root = runs._root()
        root.parent.mkdir(parents=True)
        target = self.home / 'elsewhere'
        target.mkdir(mode=0o700)
        root.symlink_to(target, target_is_directory=True)
        with self.assertRaisesRegex(SheetError, 'STORE_UNAVAILABLE'):
            runs.submit(self.job())
        self.assertEqual(list(target.iterdir()), [])
