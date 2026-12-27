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
            self.assertRegex(client.stderr, '[가-힣]')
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

    def test_non_public_addresses_cannot_confirm_default_allow(self):
        pending = self.call('deploy', countries='', defaultDeny=False, seconds=30)
        for address in ('ff02::1', '224.0.0.1', '::ffff:224.0.0.1', 'fec0::1'):
            with self.subTest(address=address):
                self.assertIn('별도 검토', self.call('evaluate', address=address)['decision'])
                self.call('confirm', address=address, confirmed=True, rejected=True)
                self.assertEqual(pending, self.call('status'))
        self.call('confirm', confirmed=True)
        self.assertFalse(self.call('restore')['canRestore'])

    def test_mapped_deny_cannot_be_bypassed_by_default_allow_or_confirmation(self):
        rule = dict(countries='', defaultDeny=False, deny='::ffff:8.8.8.8/128', seconds=30)
        self.call('deploy', rejected=True, permit='8.8.8.0/24', until=2**40, **rule)
        pending = self.call('deploy', **rule)
        for address in ('::ffff:8.8.8.8', '8.8.8.8'):
            with self.subTest(address=address):
                self.assertTrue(self.call('evaluate', address=address)['decision'].startswith('차단'))
                self.call('confirm', address=address, confirmed=True, rejected=True)
                self.assertEqual(pending, self.call('status'))
        self.call('restore')
        self.assertTrue(self.call('evaluate')['decision'].startswith('허용'))

    def test_invalid_deployment_input_does_not_create_a_policy_or_incident(self):
        for field in ('address', 'permit', 'until', 'defaultDeny'):
            with self.subTest(field=field):
                self.call('deploy', rejected=True, **{field: None})
        with sqlite3.connect(self.history.as_uri() + '?mode=ro', uri=True) as db:
            self.assertIsNone(db.execute('SELECT value FROM settings WHERE key=?', (policy_trial.SLOT,)).fetchone())
            self.assertIsNone(db.execute('SELECT id FROM events').fetchone())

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
