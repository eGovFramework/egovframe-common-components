import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest

import policy_trial


class PolicyTrialTests(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.env = dict(os.environ, HOME=home.name)
        self.history = Path(home.name) / 'Library/Application Support/MARU WorkBench/observations/history.sqlite'
        self.request = dict(device='test', service='web', path='management', reason='test', owner='operator',
                            address='8.8.8.8', country='US', deny='', permit='', countries='US', blocked='',
                            defaultDeny=True, until=0, seconds=5, approved=True)
        self.call('status')

    def call(self, action, rejected=False, **overrides):
        client = subprocess.run([sys.executable, '-I', '-B', policy_trial.__file__, action],
                                env=self.env, text=True, input=json.dumps(dict(self.request, **overrides)),
                                capture_output=True, timeout=5)
        if rejected:
            self.assertNotEqual(client.returncode, 0)
            self.assertNotIn('Traceback', client.stderr)
            return
        self.assertEqual(client.returncode, 0, client.stderr)
        result = json.loads(client.stdout)
        self.request['revision'] = result['revision']
        return result

    def test_detached_timer_restores_accepted_policy_without_another_client(self):
        self.call('deploy')
        self.call('confirm', confirmed=True)
        trial = self.call('deploy', seconds=2, countries='KR')
        self.assertTrue(self.call('evaluate')['decision'].startswith('차단'))
        self.call('confirm', confirmed=True, rejected=True)
        # All client processes have exited. Read the store directly; no lazy recovery call.
        with sqlite3.connect(self.history.as_uri() + '?mode=ro', uri=True) as db:
            alert = None
            while time.time() < trial['deadline'] + 3:
                alert = db.execute("SELECT urgent FROM events WHERE id='policy.timeout'").fetchone()
                if alert:
                    break
                time.sleep(0.05)
            self.assertEqual(alert, (1,))
            raw, = db.execute('SELECT value FROM settings WHERE key=?', (policy_trial.SLOT,)).fetchone()
            state = json.loads(raw)
            self.assertEqual(state['deadline'], 0)
            self.assertEqual(state['active']['countries'], 'US')
        self.call('status')
        self.assertTrue(self.call('evaluate', country='KR')['decision'].startswith('차단'))
        self.assertTrue(self.call('evaluate')['decision'].startswith('허용'))

    def test_approval_revision_and_manual_restore(self):
        self.call('deploy', rejected=True, approved=False)
        self.call('deploy', rejected=True, permit='8.8.8.8/32', until=1)
        pending = self.call('deploy')
        self.call('deploy', rejected=True)
        self.call('restore')
        self.call('deploy')
        self.call('confirm', rejected=True, confirmed=True, revision=pending['revision'])
        self.call('confirm', confirmed=True)
        self.assertTrue(self.call('evaluate', country='KR')['decision'].startswith('차단'))
        self.call('restore')
        self.assertTrue(self.call('evaluate', country='KR')['decision'].startswith('허용'))
        self.call('restore', rejected=True)
