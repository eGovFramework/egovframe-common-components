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

    def gitlab_discussion(self):
        change = dict(self.issue, sha='c'*40)
        note = dict(id=80, author=dict(username='dev'), body='이 줄을 고쳐주세요', resolvable=True, resolved=False,
                    position=dict(new_path='file.py', new_line=9, head_sha=change['sha']))
        thread = dict(id='abcd', individual_note=False, notes=[note])
        def response(path, params=None):
            if path == self.prefix+'/merge_requests/12':
                return change, False
            if path == self.prefix+'/merge_requests/12/discussions':
                return [thread], False
            if path == self.prefix+'/merge_requests/12/discussions/abcd':
                return thread, False
            return self.get(path, params)
        self.read.side_effect = response
        self.req['section'] = 'requests'
        self.prepare('reply')
        self.req['section'] = 'reviews'
        item = self.run_command('read')['rows'][0]
        self.assertEqual(item['state'], '미해결')
        self.assertIn('이 줄을 고쳐주세요', item['content'])
        self.assertTrue(item['reply'] and item['resolve'])
        self.req.update(thread=item['id'], threadVersion=item['version'])
        return change, thread

    def test_gitlab_reply_binds_discussion_body_and_detects_lost_post(self):
        change, thread = self.gitlab_discussion()
        self.preview()
        with patch.dict(thread['notes'][0], body='다른 요청'), self.assertRaisesRegex(ValueError, '스레드'):
            self.run_command('publish')
        with patch.dict(change, sha='f'*40), self.assertRaisesRegex(ValueError, '변경 요청'):
            self.run_command('publish')
        self.post.assert_not_called()
        self.post.side_effect = OSError()
        with self.assertRaisesRegex(ValueError, '발행 확인 필요'):
            self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/merge_requests/12/discussions/abcd/notes',
                                                        'POST', dict(body='수정')))
        thread['notes'].append(dict(id=81, body='수정', author=dict(id=self.actor, username='alice')))
        self.req['threadVersion'] = self.run_command('read')['rows'][0]['version']
        with self.assertRaisesRegex(ValueError, '게시물 #81'):
            self.preview()
        self.post.assert_called_once()

    def test_resolution_is_independent_and_blocks_outdated_threads(self):
        _, thread = self.gitlab_discussion()
        self.req['operation'] = 'resolve'
        self.preview()
        with patch.dict(thread['notes'][0]['position'], head_sha='b'*40):
            row = self.run_command('read')['rows'][0]
            self.assertFalse(row['reply'] or row['resolve'])
            with self.assertRaisesRegex(ValueError, '스레드'):
                self.run_command('publish')
        self.post.assert_not_called()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/merge_requests/12/discussions/abcd',
                                                        'PUT', dict(resolved=True)))

    def test_github_reply_uses_review_root_not_issue_comments(self):
        self.config.write_text('[remote "origin"]\n url = https://github.com/org/demo.git\n')
        self.req.update(remote=forge.remotes(self.repo)[0]['id'], section='requests')
        repo = dict(id=40, full_name='org/demo', default_branch='next', visibility='public', permissions={'pull':True})
        pr = dict(id=123, number=4, head=dict(sha='f'*40), state='open', title='fix')
        paths = {'/user':dict(login='alice', id=12), '/repos/org/demo':repo,
                 '/repos/org/demo/branches/next':dict(name='next', commit=dict(sha=self.base)),
                 '/repos/org/demo/pulls':[pr], '/repos/org/demo/pulls/4':pr}
        self.read.side_effect = lambda path, params=None: (paths[path], False)
        self.prepare('reply')
        self.req.update(section='threads')
        node = dict(id='thread123', path='docs.md', isResolved=False, isOutdated=False, viewerCanResolve=False,
                    comments=dict(totalCount=1, nodes=[dict(fullDatabaseId='4294967298', body='검토', author=dict(login='dev'))]))
        connection = dict(pageInfo=dict(hasNextPage=True, endCursor='next'), nodes=[node])
        change = dict(fullDatabaseId='123', headRefOid='f'*40, reviewThreads=connection)
        response = dict(data=dict(repository=dict(databaseId=40, pullRequest=change)))
        self.post.side_effect = lambda host, token, route, method, payload: response if route == 'graphql' else dict(id=992)
        result = self.run_command('read')
        self.assertEqual(result['cursor'], 'next')
        item = result['rows'][0]
        self.assertFalse(item['resolve'])
        self.req.update(thread=item['id'], threadVersion=item['version'])
        self.preview()
        with patch.dict(change, fullDatabaseId='99'), self.assertRaisesRegex(ValueError, '리뷰 대상'):
            self.run_command('publish')
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], ('repos/org/demo/pulls/4/comments/4294967298/replies', 'POST', dict(body='수정')))

    def test_projects_field_changes_bind_issue_board_options_and_permissions(self):
        self.config.write_text('[remote "origin"]\n url = https://github.com/org/demo.git\n')
        self.req.update(remote=forge.remotes(self.repo)[0]['id'])
        repo = dict(id=40, full_name='org/demo', default_branch='next', visibility='public', permissions={'pull':True})
        issue = dict(self.issue, number=12)
        paths = {'/user':dict(login='alice', id=12), '/repos/org/demo':repo,
                 '/repos/org/demo/branches/next':dict(name='next', commit=dict(sha=self.base)),
                 '/repos/org/demo/issues':[issue], '/repos/org/demo/issues/12':issue}
        self.read.side_effect = lambda path, params=None: (paths[path], False)
        self.prepare('field')
        self.req.update(section='projectFields')
        page = dict(hasNextPage=False)
        board = dict(id='p1', title='Sprint', url='https://github.com/orgs/org/projects/2', closed=False, viewerCanUpdate=True)
        field = dict(id='status', name='상태', options=[dict(id='todo', name='대기'), dict(id='active', name='진행')])
        value = dict(field=field, name='대기', optionId='todo')
        item = dict(project=board, id='item', updatedAt='1', isArchived=False, fieldValues=dict(nodes=[value], pageInfo=page))
        projects = dict(nodes=[board], pageInfo=page)
        current = dict(fullDatabaseId='34', projectItems=dict(nodes=[item], pageInfo=page))
        result = dict(data=dict(repository=dict(databaseId=40, projectsV2=projects, issue=current)))
        writes = []
        def dispatch(host, token, route, method, payload):
            if payload['query'].startswith('query'):
                return result
            writes.append(payload['variables']['input'])
            return dict(data=dict(updateProjectV2ItemFieldValue=dict(projectV2Item=dict(id='item'))))
        self.post.side_effect = dispatch
        row = self.run_command('read')['rows'][0]
        self.assertEqual(row['options'], [dict(id='active', name='진행')])
        self.req.update(field=row['id'], fieldVersion=row['version'], body='active')
        self.preview()
        for obj, change in ((board, dict(viewerCanUpdate=False)), (item, dict(updatedAt='2')),
                            (projects, dict(nodes=[])), (current, dict(fullDatabaseId='35')),
                            (field['options'][1], dict(name='완료'))):
            with patch.dict(obj, **change), self.assertRaises(ValueError):
                self.run_command('publish')
        self.assertFalse(writes)
        self.run_command('publish')
        self.assertEqual(writes, [dict(projectId='p1', itemId='item', fieldId='status', value=dict(singleSelectOptionId='active'))])

    def test_detail_edits_are_author_only_and_preserve_whitespace(self):
        self.issue.update(author=dict(id=self.actor, username='alice'), description='원래 내용')
        self.prepare('edit')
        self.read.side_effect = lambda path, params=None: ([dict(id=76, body='의견')], False) if path.endswith('/notes') else self.get(path, params)
        self.req.update(section='issueDetail', body='  들여쓰기')
        result = self.run_command('read')
        self.assertTrue(result['parent']['editable'])
        self.assertEqual(result['parent']['content'], '원래 내용')
        self.assertEqual(result['rows'][0]['content'], '의견')
        self.req['section'] = 'issues'
        self.preview()
        with patch.dict(self.issue, description='다른 편집'), self.assertRaises(ValueError):
            self.run_command('publish')
        with patch.dict(self.issue, author=dict(id=222)):
            outsider = self.run_command('read')['rows'][0]
            with patch.dict(self.req, version=outsider['version']), self.assertRaisesRegex(ValueError, '본인'):
                self.preview()
        self.post.assert_not_called()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/issues/12', 'PUT', dict(title='문서', description='  들여쓰기')))

    def test_reviewer_keeps_existing_members_and_rechecks_identity(self):
        change = dict(self.issue, sha='a'*40, author=dict(id=42), reviewers=[dict(id=55, username='other')])
        candidate = dict(id=87, username='dev', state='active')
        def response(path, params=None):
            if path == self.prefix+'/merge_requests/12':
                return change, False
            if path == self.prefix+'/users':
                return [candidate], False
            return self.get(path, params)
        self.read.side_effect = response
        self.req.update(section='requests', operation='reviewer', number=12, reviewed=True, body='dev',
                        object='forge:gitlab.example.org:20:4:requests:34')
        result = self.run_command('read')
        self.req.update(version=result['rows'][0]['version'], revision=result['info']['revision'])
        self.preview()
        for uid in (42, 80):
            with patch.dict(candidate, id=uid), self.assertRaises(ValueError):
                self.run_command('publish')
        with patch.dict(change, reviewers=[dict(id=66)]), self.assertRaises(ValueError):
            self.run_command('publish')
        self.post.assert_not_called()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/merge_requests/12', 'PUT', dict(reviewer_ids=[55,87])))

    def test_issue_state_change_requires_current_state_and_separate_approval(self):
        self.prepare('closeIssue')
        self.preview()
        with patch.dict(self.req, operation='reopenIssue'), self.assertRaises(ValueError):
            self.run_command('publish')
        with patch.dict(self.issue, state='closed'), self.assertRaises(ValueError):
            self.run_command('publish')
        self.post.assert_not_called()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/issues/12', 'PUT', dict(state_event='close')))

    def test_ready_transition_rejects_different_source_branch(self):
        change = dict(self.issue, sha=self.tree['sha'], author=dict(id=self.actor), draft=True, title='Draft: 문서',
                      source_project_id=5, target_project_id=4, source_branch='docs/api', target_branch='trunk')
        self.read.side_effect = lambda path, params=None: (change, False) if path.endswith('/merge_requests/12') else self.get(path, params)
        self.req.update(section='requests', operation='ready', reviewed=True, number=12, object='forge:gitlab.example.org:20:4:requests:34')
        result = self.run_command('read')
        self.req.update(version=result['rows'][0]['version'], revision=result['info']['revision'])
        self.preview()
        with patch.dict(change, source_branch='other'), self.assertRaises(ValueError):
            self.run_command('publish')
        self.post.assert_not_called()
        self.run_command('publish')
        self.assertEqual(self.post.call_args.args[2:], (self.prefix[1:]+'/merge_requests/12', 'PUT', dict(title='문서')))

    def test_resume_rejects_reused_number_and_changes_of_identity(self):
        self.prepare('comment')
        self.issue.update(title='현재 판본', updated_at='2')
        self.assertEqual(self.run_command('read')['rows'][0]['title'], '#12 현재 판본')
        with patch.dict(self.issue, id=35), self.assertRaises(ValueError):
            self.run_command('read')
        with patch.object(self, 'actor', 10), self.assertRaises(ValueError):
            self.run_command('read')
        self.post.assert_not_called()

    def test_job_read_rejects_different_commit_and_marks_allowed_failure(self):
        run = dict(id=40, status='failed', sha='b'*40, project_id=4)
        job = dict(id=88, status='failed', name='unit', stage='test', allow_failure=True, pipeline=dict(id=40, sha='b'*40))
        responses = {'/pipelines':[run], '/pipelines/40':run, '/pipelines/40/jobs':[job]}
        def response(path, params=None):
            if path.startswith(self.prefix+'/pipelines'):
                return responses[path[len(self.prefix):]], False
            return self.get(path, params)
        self.read.side_effect = response
        self.req.update(section='pipelines')
        self.prepare('retry')
        self.req.update(section='jobs')
        row = self.run_command('read')['rows'][0]
        self.assertEqual(row['state'], 'failed')
        self.assertIn('실패 허용', row['detail'])
        with patch.dict(job['pipeline'], sha='c'*40), self.assertRaises(ValueError):
            self.run_command('read')
        self.post.assert_not_called()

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
