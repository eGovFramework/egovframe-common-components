from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid


CLI = Path(__file__).resolve().parents[2] / 'Sources/CLI'
COMMAND = [sys.executable, '-I', '-S', '-B', str(CLI / 'sheet.py'), '--ipc', '1']


def new_id():
    return str(uuid.uuid4())


def request(verb, **fields):
    return {'v': 1, 'requestId': new_id(), 'verb': verb, 'input': fields}


def encode(obj):
    return json.dumps(obj, separators=(',', ':')).encode() + b'\n'


class SheetSessionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.env = {'HOME': str(self.home), 'PATH': '/usr/bin:/bin'}
        self.project = self.home / 'Example Project'
        self.project.mkdir()
        (self.project / 'pyproject.toml').write_text('[project]\nname = "example"\nversion = "1.0.0"\n')
        self.marker = self.home / 'imports'
        self.source = self.project / 'test_example.py'
        self.source.write_text(
            'from pathlib import Path\nimport time, unittest\n'
            f'with Path({str(self.marker)!r}).open("a") as marker: marker.write("x")\n'
            'class Example(unittest.TestCase):\n'
            '    def test_example(self): self.assertEqual(1, 1)\n')

    @contextmanager
    def pipe(self, exit_code=0):
        process = subprocess.Popen(COMMAND, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, cwd=self.home, env=self.env)
        try:
            yield process
        finally:
            out, err = process.communicate(timeout=5)
            self.assertEqual((process.returncode, out, err), (exit_code, b'', b''))

    def send(self, pipe, obj, rejection=None):
        pipe.stdin.write(encode(obj))
        pipe.stdin.flush()
        self.assertTrue(select.select([pipe.stdout], [], [], 5)[0], 'no response before EOF')
        reply = json.loads(pipe.stdout.readline())
        self.assertEqual((reply['v'], reply['requestId'], reply['verb']), (1, obj['requestId'], obj['verb']))
        if rejection:
            self.assertIs(reply['ok'], False)
            self.assertNotIn('data', reply)
            self.assertEqual((reply['error']['code'], reply['error']['action']), rejection)
            return reply['error']
        self.assertIs(reply['ok'], True, reply)
        self.assertNotIn('error', reply)
        return reply['data']

    def prepare(self, pipe, project=None, rejection=None):
        return self.send(pipe, request('inspect', mode='prepare', projectPath=str(project or self.project),
                                       modulePath='.', selectionId=new_id()), rejection)

    def review(self, pipe):
        prepared = self.prepare(pipe)
        self.assertEqual(prepared['readiness'], 'ready', prepared)
        self.assertTrue({'argv', 'cwd', 'planId'}.isdisjoint(prepared))
        target = {k: prepared[k] for k in ('selectionId', 'targetRevision')}
        plan = self.send(pipe, request('plan', **target))
        self.assertEqual(plan['cwd'], str(self.project))
        self.assertEqual(plan['scope'], {'modulePath': '.', 'patterns': ['test*.py', '*_test.py']})
        self.assertEqual(set(plan['effects']), {'runsProjectCode', 'mayWriteFiles', 'mayUseNetwork'})
        self.assertFalse(self.marker.exists())
        return request('execute', **target, confirmation='runOnce', planId=plan['planId'], runId=new_id())

    def assert_unreserved(self, pipe, approval):
        self.send(pipe, request('status', runId=approval['input']['runId']), ('RUN_NOT_FOUND', 'active'))
        self.assertIsNone(self.send(pipe, request('status', active=True))['run'])
        self.assertFalse(self.marker.exists())

    def test_frames_at_limit_and_corrupt_frames_never_run_next_request(self):
        line = encode(request('status', active=True))
        full = line[:-1].ljust(1_048_576) + b'\n'
        good = subprocess.run(COMMAND, input=full + encode(request('status', active=True)), cwd=self.home, env=self.env,
                              timeout=5, capture_output=True)
        self.assertEqual((good.returncode, good.stderr), (0, b''))
        self.assertEqual([json.loads(row)['data'] for row in good.stdout.splitlines()], [{'run': None}] * 2)
        for bad in (b' ' + full, b'\xef\xbb\xbf' + line, b'\xff' + line,
                    line.replace(b'"active":true', b'"active":false,"act\\u0069ve":true'),
                    line.replace(b'"v":1', b'"v":2,"v":1')):
            with self.subTest(prefix=bad[:32]):
                result = subprocess.run(COMMAND, input=bad + line, cwd=self.home, env=self.env,
                                        timeout=5, capture_output=True)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (2, b'', b''))

    def test_contract_rejections_do_not_reflect_supplied_values(self):
        normal = request('status', active=True)
        for obj, code in ((dict(normal, v=2), 'UNSUPPORTED_VERSION'),
                          (dict(normal, v=True), 'BAD_REQUEST'),
                          (dict(normal, v=1.0), 'BAD_REQUEST'),
                          (dict(normal, extra='PRIVATE'), 'BAD_REQUEST'),
                          (request('status', active=1), 'BAD_REQUEST'),
                          (request('status', active=True, runId=new_id()), 'BAD_REQUEST'),
                          (request('cancel', active=True), 'BAD_REQUEST'),
                          (request('cancel', runId=str(uuid.UUID(int=0))), 'BAD_REQUEST'),
                          (request('plan', selectionId=new_id(), targetRevision='sha256:' + 'A' * 64), 'BAD_REQUEST'),
                          (request('shell', command='PRIVATE'), 'UNSUPPORTED_VERB')):
            with self.subTest(code=code), self.pipe(2) as pipe:
                error = self.send(pipe, obj, (code, 'repair'))
                self.assertNotIn('PRIVATE', str(error))

    def test_inventory_rejects_unlisted_sibling_and_same_path_replacement(self):
        sibling = self.home / 'Example Project other'
        shutil.copytree(self.project, sibling)
        with self.pipe() as pipe:
            self.send(pipe, request('inspect', mode='inventory', root=str(self.project)))
            before = self.prepare(pipe)
            self.prepare(pipe, sibling, ('OUT_OF_SCOPE', 'select'))
            self.project.rename(self.home / 'old')
            sibling.rename(self.project)
            self.prepare(pipe, rejection=('SELECTION_CHANGED', 'select'))
            self.send(pipe, request('inspect', mode='inventory', root=str(self.project)))
            self.assertNotEqual(self.prepare(pipe)['projectId'], before['projectId'])
        self.assertFalse(self.marker.exists())

    def test_closing_review_and_truncating_approval_do_not_authorize_new_session(self):
        with self.pipe() as pipe:
            discarded = self.review(pipe)
        with self.pipe(2) as pipe:
            truncated = self.review(pipe)
            pipe.stdin.write(encode(truncated)[:-1])
        with self.pipe() as pipe:
            for approval in (discarded, truncated):
                self.send(pipe, approval, ('SESSION_LOST', 'inspect'))
                self.assert_unreserved(pipe, approval)

    def test_approval_cannot_supply_execution_settings_or_implicit_confirmation(self):
        with self.pipe() as control:
            for update in ({'argv': ['PRIVATE']}, {'cwd': 'PRIVATE'}, {'confirmation': True}):
                with self.subTest(update=update), self.pipe(2) as pipe:
                    approval = self.review(pipe)
                    approval['input'].update(update)
                    error = self.send(pipe, approval, ('BAD_REQUEST', 'repair'))
                    self.assertNotIn('PRIVATE', str(error))
                self.assert_unreserved(control, approval)

    def test_superseded_plan_and_source_change_are_rejected_before_reservation(self):
        with self.pipe() as pipe:
            old = self.review(pipe)
            target = {k: old['input'][k] for k in ('selectionId', 'targetRevision')}
            self.send(pipe, request('plan', **target))
            self.send(pipe, old, ('PLAN_INVALID', 'inspect'))
            self.assert_unreserved(pipe, old)
            approval = self.review(pipe)
            stat = self.source.stat()
            self.source.write_text(self.source.read_text().replace('(1, 1)', '(1, 2)'))
            os.utime(self.source, ns=(stat.st_atime_ns, stat.st_mtime_ns))
            self.send(pipe, approval, ('TARGET_CHANGED', 'inspect'))
            self.assert_unreserved(pipe, approval)
            self.source.write_text(self.source.read_text().replace('(1, 2)', '(1, 1)'))
            self.send(pipe, request('execute', **approval['input']), ('SESSION_LOST', 'inspect'))
            self.assert_unreserved(pipe, approval)

    def test_expiry_includes_exactly_five_minutes_and_prevents_reuse(self):
        with patch.dict(os.environ, self.env, clear=True):
            from sheet import Session, SheetError

            instant = time.monotonic()
            session = Session(clock=lambda: instant)
            prepared = session.dispatch('inspect', {'mode': 'prepare', 'projectPath': str(self.project),
                                                    'modulePath': '.', 'selectionId': new_id()})
            target = {k: prepared[k] for k in ('selectionId', 'targetRevision')}
            plan = session.dispatch('plan', target)
            approval = dict(target, planId=plan['planId'], runId=new_id(), confirmation='runOnce')
            instant += 300
            with self.assertRaisesRegex(SheetError, '^APPROVAL_EXPIRED$'):
                session.dispatch('execute', approval)
            with self.assertRaisesRegex(SheetError, '^SESSION_LOST$'):
                session.dispatch('execute', approval)
            with self.assertRaisesRegex(SheetError, '^RUN_NOT_FOUND$'):
                session.dispatch('status', {'runId': approval['runId']})
            self.assertFalse(self.marker.exists())

    def test_cancel_on_control_pipe_and_duplicate_approval_observe_one_run(self):
        self.source.write_text(self.source.read_text().replace('self.assertEqual(1, 1)', 'time.sleep(10)'))
        with self.pipe() as review, self.pipe() as control:
            approval = self.review(review)
            run_id = approval['input']['runId']
            run = self.send(review, approval)['run']
            self.assertEqual(run['runId'], run_id)
            deadline = time.monotonic() + 5
            while (not self.marker.exists() or not self.marker.stat().st_size) and time.monotonic() < deadline:
                if run['phase'] == 'finished':
                    break
                time.sleep(0.02)
                run = self.send(control, request('status', runId=run_id))['run']
            for _ in range(2):
                run = self.send(control, request('cancel', runId=run_id))['run']
            deadline = time.monotonic() + 5
            while not run['terminationConfirmed'] and time.monotonic() < deadline:
                time.sleep(0.02)
                run = self.send(control, request('status', runId=run_id))['run']
            self.assertEqual((run['phase'], run['outcome']), ('finished', 'stopped'), run)
            self.assertEqual(self.send(review, request('execute', **approval['input']))['run'], run)
            conflict = dict(approval['input'], runId=new_id())
            self.send(review, request('execute', **conflict), ('PLAN_CONSUMED', 'status'))
            self.send(control, request('status', runId=conflict['runId']), ('RUN_NOT_FOUND', 'active'))
            self.assertEqual(self.prepare(control)['latestRunId'], run_id)
            self.assertEqual(self.marker.read_text(), 'x')
