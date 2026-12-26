import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import forge
import forge_publish
import project_tasks


class ForgeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.repo = self.root/'app'
        (self.repo/'.git').mkdir(parents=True)
        self.config = self.repo/'.git/config'
        self.config.write_text('[remote "work"]\n url = git@gitlab.example.org:lab/group/clone.git\n'
                               '[remote "bad"]\n url = https://name:password@gitlab.com/private/private\n')
        self.tree = dict(branch='docs/api', sha='a'*40, key='tree', path=str(self.repo))
        self.patch(forge_publish.workbench, 'STATE', self.root/'state/packages')
        self.patch(forge.git_accounts, 'hosts', return_value=['github.com','gitlab.example.org','gitlab.com'])
        self.account = self.patch(forge.git_accounts, 'credentials', return_value=([], 'alice', 'keyring-test-value'))
        self.network = self.patch(forge.network, 'read_profile', return_value=('personal', {'github': True}))
        self.patch(forge, 'local', return_value=self.tree)
        self.post = self.patch(forge.git_accounts, 'request', return_value={'iid': 17})
        self.read = self.patch(forge.browser.Browser, 'get', side_effect=self.get)
        self.req = dict(remote=forge.remotes(self.repo)[0]['id'], path=str(self.repo), section='issues', page=1)
        self.name = 'lab/group/app'
        self.root_id = 4
        self.level = 30
        self.actor = 20
        self.base = 'b'*40
        self.issue = dict(iid=12, id=34, title='원본', state='opened', updated_at='1', labels=['할 일'])
        self.prefix = '/projects/lab%2Fgroup%2Fapp'

    def patch(self, target, name, *args, **kwargs):
        p = patch.object(target, name, *args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def get(self, path, params=None):
        if path == '/user':
            return dict(username='alice', id=self.actor), False
        if path in (self.prefix, '/projects/lab%2Fgroup%2Fclone'):
            parent = path == self.prefix
            return dict(id=self.root_id if parent else 5, path_with_namespace=self.name if parent else 'lab/group/clone',
                        visibility='public', default_branch='trunk', issues_enabled=True,
                        permissions=dict(project_access=dict(access_level=self.level)),
                        forked_from_project=None if parent else dict(id=self.root_id, path_with_namespace=self.name)), False
        if path.endswith('/branches/trunk'):
            return dict(name='trunk', commit=dict(id=self.base)), False
        if path.endswith('/branches/docs%2Fapi'):
            return dict(name='docs/api', commit=dict(id='a'*40)), False
        if path == self.prefix+'/issues':
            return [self.issue], True
        if path == self.prefix+'/issues/12':
            return self.issue, False
        if path == self.prefix+'/merge_requests':
            return [dict(self.issue, sha='c'*40)], False
        if path == self.prefix+'/boards':
            return [dict(lists=[dict(label={'name': x}) for x in ('할 일', '검토')])], False
        raise AssertionError(path)

    def run_command(self, action):
        return forge.command(self.repo, 'forge-'+action, self.req)

    def prepare(self, op):
        value = self.run_command('read')
        item = value['rows'][0]
        self.req.update(revision=value['info']['revision'], operation=op, reviewed=True, title='문서', body='수정',
                        number=item['number'], object=item['id'], version=item['version'])

    def preview(self):
        self.req['ticket'] = self.run_command('preview')['ticket']

    def test_local_discovery_and_policy_never_use_account(self):
        result = self.run_command('local')
        self.assertEqual([r['name'] for r in result['remotes']], ['lab/group/clone'])
        self.network.assert_not_called()
        self.network.return_value = 'si', {'github': True}
        with self.assertRaises(ValueError): self.run_command('read')
        self.account.assert_not_called()
        self.read.assert_not_called()

    def test_web_identity_and_scoped_numbers(self):
        result = self.run_command('read')
        self.assertTrue(result['more'])
        issue = result['rows'][0]
        self.assertEqual(issue['url'], 'https://gitlab.example.org/lab/group/app/-/issues/12')
        self.req['section'] = 'requests'
        change = self.run_command('read')['rows'][0]
        self.assertNotEqual(change['id'], issue['id'])
        self.assertTrue(change['title'].startswith('!12'))
        self.req['section'] = 'issues'
        self.actor += 1
        self.assertNotEqual(self.run_command('read')['rows'][0]['id'], issue['id'])

    def test_draft_uses_source_project_and_upstream_default_branch(self):
        self.prepare('draft'); self.preview(); self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], ('projects/lab%2Fgroup%2Fclone/merge_requests', 'POST',
            dict(title='Draft: 문서', description='수정', source_branch='docs/api', target_branch='trunk',
                 target_project_id=4, remove_source_branch=False)))
        with self.assertRaises(ValueError): self.preview()
        self.post.assert_called_once()

    def test_changes_after_preview_and_failed_response_never_replay(self):
        self.prepare('issue'); self.preview()
        for key, value in [('actor', 30), ('level', 10), ('base', 'e'*40), ('root_id', 15)]:
            with self.subTest(key=key), patch.object(self, key, value), self.assertRaises(ValueError):
                self.run_command('publish')
        with patch.dict(self.tree, sha='d'*40), self.assertRaises(ValueError): self.run_command('publish')
        with patch.dict(self.req, body='다른 내용'), self.assertRaises(ValueError): self.run_command('publish')
        self.post.assert_not_called()
        self.post.side_effect = ValueError('connection closed')
        with self.assertRaisesRegex(ValueError, '발행 확인 필요'): self.run_command('publish')
        with self.assertRaisesRegex(ValueError, '발행 확인 필요'): self.preview()
        self.issue.update(title='문서', description='수정', author=dict(id=self.actor))
        with self.assertRaisesRegex(ValueError, '게시물 #12'): self.preview()
        self.post.assert_called_once()
        for path in (self.root/'state/forge').iterdir():
            self.assertNotIn('수정', path.read_text())
            self.assertNotIn('keyring-test-value', path.read_text())

    def test_board_move_rejects_competing_label_update(self):
        self.prepare('label'); self.req.update(title='할 일', body='검토'); self.preview()
        self.issue['labels'].append('동시 변경')
        with self.assertRaises(ValueError): self.run_command('publish')
        self.post.assert_not_called()

    def test_wiki_detects_concurrent_edits_and_keeps_markdown_whitespace(self):
        current = dict(slug='docs/home', title='문서', content='처음', format='markdown')
        self.read.side_effect = lambda path, params=None: (current, False) if path == self.prefix+'/wikis/docs%2Fhome' else self.get(path, params)
        self.prepare('wiki')
        self.req.update(slug='docs/home', body='  들여쓰기\\n')
        self.req['version'] = self.run_command('wiki')['version']
        self.preview()
        current['content'] = '다른 사람의 수정'
        with self.assertRaisesRegex(ValueError, 'Wiki 원문'): self.run_command('publish')
        self.post.assert_not_called()
        self.req['version'] = self.run_command('wiki')['version']
        self.preview()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[4]['content'], '  들여쓰기\\n')

    def test_checks_are_bound_to_the_selected_change_and_head(self):
        self.req['section'] = 'requests'
        item = self.run_command('read')['rows'][0]
        change = dict(self.issue, sha='c'*40)
        def response(path, params=None):
            if path.endswith('/merge_requests/12'):
                return change, False
            if path.endswith('/merge_requests/12/pipelines'):
                return [dict(id=71, sha='e'*40, status='success'), dict(id=72, sha='c'*40, status='failed')], False
            return self.get(path, params)
        self.read.side_effect = response
        self.req.update(section='checks', number=12, object=item['id'], version=item['version'])
        self.assertEqual([row['state'] for row in self.run_command('read')['rows']], ['failed'])
        change['sha'] = 'd'*40
        with self.assertRaisesRegex(ValueError, '변경 요청'): self.run_command('read')

    def test_external_fork_pipeline_is_never_retried(self):
        self.prepare('retry')
        with self.assertRaisesRegex(ValueError, 'Fork'): self.preview()
        self.post.assert_not_called()

    def test_rejected_input_and_no_approval(self):
        self.prepare('comment')
        for body in ('Fixes #12', '본문\n/close', 'password=example', str(Path('/Users') / 'demo' / 'doc'), '/home/demo/doc'):
            with self.subTest(body=body), patch.dict(self.req, body=body), self.assertRaises(ValueError): self.preview()
        self.patch(project_tasks.portfolio, 'project_group', return_value='personal')
        self.patch(project_tasks.portfolio, 'candidates', return_value=[('personal', self.repo)])
        with self.assertRaisesRegex(ValueError, '게시 승인'):
            project_tasks.command(['forge-publish', str(self.repo)])
        self.post.assert_not_called()

    def test_local_forms_require_same_worktree_but_no_credentials(self):
        template = self.repo/'.gitlab/issue_templates/bug.md'
        template.parent.mkdir(parents=True)
        template.write_text('현상과 기대 결과')
        req = dict(self.req, treeKey='tree', treeSHA='a'*40, operation='issue')
        forms = forge.command(self.repo, 'forge-templates', req)
        self.assertEqual([form['body'] for form in forms], ['현상과 기대 결과'])
        with self.assertRaises(ValueError):
            forge.command(self.repo, 'forge-templates', dict(req, treeSHA='c'*40))
        self.account.assert_not_called()
        self.post.assert_not_called()
        self.read.assert_not_called()
    def test_github_rejects_unrelated_fork_and_filters_pr_issue_rows(self):
        self.config.write_text('[remote "origin"]\n url = https://github.com/me/demo.git\n')
        self.req['remote'] = forge.remotes(self.repo)[0]['id']
        repo = dict(id=40, full_name='org/demo', default_branch='next', visibility='public',
                    permissions={'pull':True}, has_issues=True)
        source = dict(repo, id=41, full_name='me/demo', fork=True, parent=repo, permissions={'push':True})
        self.read.side_effect = lambda path, params=None: ({'/user': dict(login='alice', id=12),
            '/repos/me/demo': source, '/repos/org/demo': repo, '/repos/org/demo/branches/next': dict(name='next', commit={'sha':self.base}),
            '/repos/org/demo/issues': [dict(self.issue, number=12), {'pull_request':{}}]}[path], False)
        result = self.run_command('read')
        self.assertEqual([r['url'] for r in result['rows']], ['https://github.com/org/demo/issues/12'])
        source['parent'] = dict(repo, id=52)
        with self.assertRaises(ValueError): self.run_command('read')
        self.post.assert_not_called()
