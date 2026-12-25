import json
import sys
import unittest
import tempfile
import portfolio
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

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

    def test_forks_take_priority_over_personal_and_organization_ownership(self):
        def repo(name, fork=False, org=False):
            return dict(full_name=name,owner=dict(type='Organization' if org else 'User'),fork=fork)
        rows = [repo('Me/openssl'),repo('org/app',org=True),repo('other/shared'),
                repo('me/egovframe',True),repo('me/openssh',True),repo('org/openssl',True,True),
                repo('me/unrelated',True)]
        with tempfile.TemporaryDirectory() as tmp, patch.object(portfolio.w,'HOME',Path(tmp).resolve()):
            self.response.read.side_effect = [json.dumps(rows).encode(),b'{"login":"me"}']
            result = self.fetch('repos')
            self.assertEqual([r['category'] for r in result['rows']],
                             ['personal','si','si','public','public','public','public'])
            self.assertEqual(portfolio.cached_category('github.com','ME/egovframe'),'public')
            self.assertIsNone(portfolio.cached_category('git.example.org','me/egovframe'))

    def test_sync_fetches_all_pages_and_manual_gitlab_url_uses_the_same_rules(self):
        host = 'git.example.org'
        user = dict(path_with_namespace='me/mine',namespace=dict(kind='user'))
        team = dict(path_with_namespace='team/nested/api',namespace=dict(kind='group'))
        fork = dict(team,forked_from_project=dict(id=75))
        with tempfile.TemporaryDirectory() as tmp, patch.object(portfolio.w,'HOME',Path(tmp).resolve()), \
             patch.object(remote.Browser,'get',side_effect=[([user],True),({'username':'me'},False),
                          ([team],False),(fork,False),({'username':'me'},False)]) as api:
            self.fetch('sync-groups',host=host)
            self.assertEqual(api.call_args_list[2].args[1]['page'],2)
            self.assertEqual(portfolio.cached_category(host,'me/mine'),'personal')
            self.assertEqual(portfolio.cached_category(host,'team/nested/api'),'si')
            result=self.fetch('category',url='git@git.example.org:team/nested/api.git')
            self.assertEqual(result['category'],'public')
            self.assertEqual(portfolio.cached_category(host,'team/nested/api'),'public')
            self.assertEqual(api.call_args_list[3].args[0],'/projects/team%2Fnested%2Fapi')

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

    def test_missing_gitlab_directory_offers_parent_navigation(self):
        self.response.read.return_value = b'[]'
        for status in (200,404):
            self.response.status = status
            with self.assertRaisesRegex(remote.BrowserError, '상위 폴더'):
                self.fetch('tree', host='git.example.org', repo='team/app', path='deleted', ref='a'*40)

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

    def test_refresh_rebuilds_github_path_from_branch_tip(self):
        tip, parent, child = 'a'*40, 'b'*40, 'c'*40
        self.response.read.side_effect = [json.dumps(item).encode() for item in (
            dict(ref='refs/heads/feature/work', object=dict(type='commit', sha=tip)),
            dict(tree=[dict(type='tree', path='src', sha=parent)]),
            dict(tree=[dict(type='tree', path='app', sha=child)]),
            dict(tree=[dict(type='blob', path='removed')]))]
        result = self.fetch('resolve', repo='owner/name', ref='feature/work', kind='branch',
                            previous='d'*40, path='src/app/removed')
        self.assertEqual(result['selection'], dict(id='feature/work', kind='branch', sha=tip))
        self.assertEqual([r['sha'] for r in result['folders']], [parent, child])
        self.assertIn('폴더', result['notice'])
        self.assertEqual([call.args[1] for call in self.client.request.call_args_list],
                         ['/repos/owner/name/git/' + s for s in ('ref/heads/feature%2Fwork', 'trees/'+tip,
                                                                 'trees/'+parent, 'trees/'+child)])

    def test_refresh_peels_github_tag_not_same_named_branch(self):
        self.response.read.side_effect = [json.dumps(item).encode() for item in (
            dict(ref='refs/tags/release', object=dict(type='tag', sha='a'*40)),
            dict(object=dict(type='commit', sha='b'*40)))]
        result = self.fetch('resolve', repo='owner/name', ref='release', kind='tag')
        self.assertEqual(result['selection'], dict(id='release', kind='tag', sha='b'*40))
        self.assertEqual([call.args[1] for call in self.client.request.call_args_list],
                         ['/repos/owner/name/git/ref/tags/release', '/repos/owner/name/git/tags/'+'a'*40])

    def test_gitlab_tag_uses_commit_not_annotation_and_deleted_ref_fails(self):
        item = dict(name='release/v1', target='a'*40, commit=dict(id='b'*40))
        self.response.read.side_effect = [json.dumps([item]).encode(), json.dumps(item).encode()]
        args = dict(host='git.example.org', repo='team/group/repo')
        row = self.fetch('tags', **args)['rows'][0]
        self.assertEqual(row, dict(id=item['name'], kind='tag', sha='b'*40))
        args.update(ref=row['id'], kind=row['kind'])
        self.assertEqual(self.fetch('resolve', **args)['selection'], row)
        self.assertTrue(self.client.request.call_args.args[1].endswith('/repository/tags/release%2Fv1'))
        self.response.status = 404
        with self.assertRaises(remote.BrowserError):
            self.fetch('resolve', **args)

    def test_merge_keeps_both_parents(self):
        self.response.read.return_value = json.dumps([dict(sha='merge', parents=[dict(sha='one'), dict(sha='two')],
            commit=dict(message='subject\nbody', author=dict(name='name'), committer=dict(date='2026-12-01')))]).encode()
        row = self.fetch('commits', repo='owner/name')['rows'][0]
        self.assertEqual(row['detail'], 'subject')
        self.assertEqual(row['parents'], ['one', 'two'])


if __name__ == '__main__':
    unittest.main()
