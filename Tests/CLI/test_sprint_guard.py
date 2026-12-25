from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import relay
import sprint_guard
import test_relay


class SprintApproval(unittest.TestCase):
    def setUp(self):
        test_relay.ManagedSession.setUp(self)
        self.request = dict(project=self.project, terminal='terminal')
        self.git('init', '-b', 'main')
        self.git('commit', '-m', 'initial', '--allow-empty')

    def git(self, *args):
        subprocess.run(['/usr/bin/git', '-c', 'user.name=Example', '-c', 'user.email=test@example.invalid',
                        '-c', 'core.hooksPath=/dev/null', *args], cwd=self.project, capture_output=True,
                       env={'PATH': '/usr/bin:/bin', 'GIT_CONFIG_NOSYSTEM': '1', 'HOME': self.project}, check=True)

    def launch(self):
        plan = sprint_guard.main('plan', self.request)
        reply = sprint_guard.main('launch', dict(self.request, token=plan['token']))
        return reply['checkpoint']

    def test_resume_requires_matching_branch_and_keeps_checkpoint(self):
        sid = self.launch()
        with patch.object(relay.subprocess, 'call', return_value=0):
            relay.main('attach', dict(id=sid))
        request = dict(self.request, id=sid)
        old = sprint_guard.main('resume-plan', request)
        self.git('checkout', '-b', 'other')
        with self.assertRaisesRegex(ValueError, '브랜치'):
            sprint_guard.main('resume', dict(request, token=old['token']))
        with patch.object(relay, 'snapshot', side_effect=AssertionError('offline only')):
            self.assertEqual([sid], [item['id'] for item in sprint_guard.main('checkpoints', self.request)])
        self.git('checkout', 'main')
        fresh = sprint_guard.main('resume-plan', request)
        resumed = sprint_guard.main('resume', dict(request, token=fresh['token']))
        self.assertEqual(resumed['checkpoint'], sid)
        with self.assertRaises(ValueError):
            sprint_guard.main('resume', dict(request, token=fresh['token']))

    def test_dirty_file_modified_twice_invalidates_approval_and_attach(self):
        file = Path(self.project)/'changes.txt'
        file.write_text('one')
        plan = sprint_guard.main('plan', self.request)
        file.write_text('two changes')
        with self.assertRaises(ValueError):
            sprint_guard.main('launch', dict(self.request, token=plan['token']))
        self.assertFalse(self.db.sessions())
        sid = self.launch()
        file.write_text('third change')
        with patch.object(relay.subprocess, 'call') as omp:
            with self.assertRaisesRegex(ValueError, '미커밋'):
                relay.main('attach', dict(id=sid))
            omp.assert_not_called()

    def test_permission_and_reserve_rechecked_before_resume(self):
        sid = self.launch()
        with patch.object(relay.subprocess, 'call', return_value=0):
            relay.main('attach', dict(id=sid))
        request = dict(self.request, id=sid)
        permission = relay.read(relay.ROOT/sid/'scope.json')['permission']
        with patch.object(relay.permissions, 'effective', return_value='write' if permission == 'read' else 'read'):
            with self.assertRaisesRegex(ValueError, '권한'):
                sprint_guard.main('resume-plan', request)
        self.snapshot['accounts'] = []
        with self.assertRaisesRegex(ValueError, '예비량'):
            sprint_guard.main('resume-plan', request)
        relay.main('clear', dict(id=sid))
        self.assertEqual([], sprint_guard.main('checkpoints', self.request))
