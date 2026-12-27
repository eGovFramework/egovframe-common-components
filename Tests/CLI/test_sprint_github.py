import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import uuid

import sprint_github as gh


class SprintGitHubTests(unittest.TestCase):
    def setUp(self):
        self.viewer = dict(id='A', login='tester')
        self.issue = dict(id='I', number=3, updatedAt='v1')
        self.repo = dict(id='R', nameWithOwner='team/repo', owner=dict(id='O'), visibility='PRIVATE',
                         isFork=True, viewerPermission='WRITE', hasIssuesEnabled=True, issueOrPullRequest=self.issue)
        self.identity = dict(account='tester', accountID='A', workspace='team/repo', ownerID='O',
                             repositoryID='R', visibility='PRIVATE', fork=True, permission='WRITE', issues=True)
        self.request = dict(project='/fixture', number=3, identity=self.identity, operation='댓글', base='I:v1',
                            approvalID=str(uuid.uuid4()), publicationID=str(uuid.uuid4()), body='note', expires=120)

    def run_command(self, args, replies):
        with patch.object(gh, 'repository', return_value='team/repo'), patch.object(gh.time, 'time', return_value=100), \
             patch.object(gh.network, 'run', return_value=(0, 'fixture', '')), patch.object(gh, 'graphql', side_effect=replies) as api:
            return gh.command(args, self.request), api.call_count

    def test_deep_read_input_reports_only_request_error(self):
        with tempfile.TemporaryDirectory() as home:
            result = subprocess.run([sys.executable, '-I', '-B', gh.__file__, 'read'],
                                    input=b'['*1100 + b'"synthetic"' + b']'*1100, capture_output=True,
                                    env={'HOME':home, 'PATH':'/usr/bin:/bin'})
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b'')
        self.assertEqual(result.stderr.decode().strip(), 'GitHub 요청을 확인하세요.')

    def test_policy_precedes_authentication(self):
        with patch.object(gh.network, 'read_profile', return_value=('public', {})), \
             patch.object(gh.network, 'run', side_effect=AssertionError):
            self.assertEqual(gh.command(['inspect'], self.request)['error'], 'scope')

    def test_account_switch_prevents_selected_read(self):
        result, calls = self.run_command(['read'], [dict(viewer=dict(id='B', login='tester'), repository=self.repo)])
        self.assertEqual((result['error'], calls), ('scope', 1))

    def test_conflict_or_expired_approval_never_mutates(self):
        data = dict(viewer=self.viewer, repository=self.repo)
        for version, expiry, error in [('v2', 120, 'conflict'), ('v1', 99, 'expired')]:
            self.issue['updatedAt'] = version
            self.request['expires'] = expiry
            result, calls = self.run_command(['post', '--approve'], [data])
            self.assertEqual((result['error'], result['attempted'], calls), (error, False, 1))

    def test_ambiguous_write_reconciles_marker_and_author_only(self):
        data = dict(viewer=self.viewer, repository=self.repo)
        result, _ = self.run_command(['post', '--approve'], [data, TimeoutError('do not echo')])
        self.assertEqual(result, dict(error='offline', attempted=True))
        marker = '<!-- maru:' + self.request['publicationID'].upper() + ' -->'
        self.issue['comments'] = dict(nodes=[dict(id='foreign', body=marker, author=dict(login='other')),
                                             dict(id='match', body='note\n\n' + marker, author=self.viewer)])
        result, calls = self.run_command(['reconcile'], [data, data])
        self.assertEqual((result['resultID'], calls), ('match', 2))
        self.assertNotIn(marker, str(result))
