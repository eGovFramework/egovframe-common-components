import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import remote_browser as remote


class RemoteTests(unittest.TestCase):
    def setUp(self):
        patcher = patch.object(remote.http.client, 'HTTPSConnection')
        self.connection = patcher.start()
        self.addCleanup(patcher.stop)
        self.client = self.connection.return_value
        self.response = self.client.getresponse.return_value
        self.response.status = 200
        self.response.getheader.side_effect = {}.get
        accounts = SimpleNamespace(hosts=lambda: ['github.com', 'git.example.org'], token=Mock(return_value='test-credential'))
        self.accounts = accounts
        modules = patch.dict(sys.modules, git_accounts=accounts)
        modules.start()
        self.addCleanup(modules.stop)

    def fetch(self, action, host='github.com', **args):
        return json.loads(remote.run(action, dict(args, host=host)))

    def test_foreign_host_or_path_cannot_receive_credentials(self):
        with self.assertRaises(remote.BrowserError):
            self.fetch('repos', host='github.com@other.test')
        self.accounts.token.assert_not_called()
        for name in ('other/../user', 'a/..', 'a/b?token=x', 'a/b%2fc', 'a/b\\c'):
            with self.assertRaises(remote.BrowserError):
                self.fetch('issues', repo=name, host='git.example.org')
        self.connection.assert_not_called()

    def test_redirect_is_not_followed_or_reported_with_credentials(self):
        self.response.status = 302
        self.response.getheader.side_effect = {'Location': 'https://other.test/test-credential'}.get
        with self.assertRaises(remote.BrowserError) as caught:
            self.fetch('repos')
        self.assertNotIn('test-credential', str(caught.exception))
        self.assertEqual(self.connection.call_count, 1)
        self.response.read.assert_not_called()

    def test_nested_group_and_untrusted_folder_remain_data(self):
        self.response.read.return_value = b'[{"type":"blob","id":"abc","name":"file.swift"}]'
        self.response.getheader.side_effect = {'X-Next-Page': '3'}.get
        result = self.fetch('tree', host='git.example.org', repo='team/mobile/app', path='x &ref=evil', ref='release/1', page='2')
        method, url = self.client.request.call_args.args
        self.assertEqual(method, 'GET')
        parsed = urlsplit(url)
        self.assertEqual(parsed.path, '/api/v4/projects/team%2Fmobile%2Fapp/repository/tree')
        self.assertEqual(parse_qs(parsed.query)['ref'], ['release/1'])
        self.assertEqual(parse_qs(parsed.query)['path'], ['x &ref=evil'])
        self.assertTrue(result['more'])
        self.assertEqual(result['rows'][0]['id'], 'file.swift')

    def test_issues_skip_pull_only_page_without_losing_pagination(self):
        self.response.read.return_value = b'[{"pull_request":{}}]'
        self.response.getheader.side_effect = {'Link': '<https://foreign.test/>; rel="next"'}.get
        result = self.fetch('issues', repo='owner/name')
        self.assertEqual(result['rows'], [])
        self.assertTrue(result['more'])
        self.assertEqual(self.connection.call_count, 1)

    def test_raw_preview_cuts_utf8_safely_and_hides_reflected_secret(self):
        body = b'test-credential'.ljust(remote.PREVIEW - 1, b'x') + '한글'.encode()
        self.response.read.side_effect = lambda n: body[:n]
        result = self.fetch('blob', repo='owner/name', sha='f' * 40)
        self.response.read.assert_called_once_with(remote.PREVIEW + 1)
        self.assertTrue(result['notice'])
        self.assertNotIn('test-credential', result['text'])
        self.assertTrue(result['text'].endswith('xxx'))
        for binary in (b'x\x00y', b'\xff\xff'):
            with self.assertRaises(remote.BrowserError):
                remote.preview(binary)

    def test_merge_keeps_both_parents(self):
        self.response.read.return_value = json.dumps([dict(sha='merge', parents=[dict(sha='one'), dict(sha='two')],
            commit=dict(message='subject\nbody', author=dict(name='name'), committer=dict(date='2026-12-01')))]).encode()
        row = self.fetch('commits', repo='owner/name')['rows'][0]
        self.assertEqual(row['detail'], 'subject')
        self.assertEqual(row['parents'], ['one', 'two'])


if __name__ == '__main__':
    unittest.main()
