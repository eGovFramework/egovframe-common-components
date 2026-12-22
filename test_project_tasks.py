import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import project_tasks as t


class ProjectTasks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.folder = self.home/'Developer/personal/app'
        (self.folder/'.git').mkdir(parents=True)
        config = self.folder/'.git/config'
        config.write_text('[remote "origin"]\n url = git@github.com:team/example.git\n')
        replace = patch.multiple(t.w, HOME=self.home, STATE=self.home/'state/packages')
        replace.start()
        self.addCleanup(replace.stop)

    def test_local_sources_without_running_project_code(self):
        for name, text in [('README.md','- [ ] 점검\n```md\n- [x] 예제\n```'), ('TODO.md','  * [X] 완료'),
                           ('PROGRESS.md','1. [ ] 다음'), ('main.swift','let a = 1 // TODO: 변경\n/* FIXME: 테스트 */'),
                           ('sample.py','# HACK: 임시\nTODO = 3'), ('node_modules/lib.js','// FIXME: 제외'),
                           ('tasks/2026-01-01-test/README.md','---\ntitle: 상태 확인\nstatus: paused\ntype: basic\n---\n'),
                           ('tasks/archive/README.md', '- [ ] 제외'), ('tasks/_templates/basic/README.md','- [ ] 예제')]:
            path = self.folder/name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        (self.home/'private.py').write_text('# TODO: 제외')
        (self.folder/'link.py').symlink_to(self.home/'private.py')
        (self.folder/'outside').symlink_to(self.home)
        with patch('subprocess.run', side_effect=AssertionError):
            data = t.command(['list',str(self.folder)])
        self.assertFalse((self.home/'state').exists())
        self.assertEqual(data['repo'],'team/example')
        rows = {row['title']:row for row in data['rows']}
        self.assertEqual(set(rows), {'점검','완료','다음','변경','테스트','임시','상태 확인'})
        self.assertEqual(rows['테스트']['detail'], 'main.swift:2')
        self.assertTrue(rows['완료']['closed'])
        self.assertEqual(rows['상태 확인']['status'],'paused')
        self.assertEqual(rows['임시']['kind'],'TODO')

    def test_worktree_branch_overrides_only_own_status(self):
        sibling = self.folder.parent/'app-test'
        entry = self.folder/'.git/worktrees/app-test'
        entry.mkdir(parents=True)
        (self.folder/'tasks/_templates').mkdir(parents=True)
        for root, status in [(self.folder,'active'),(sibling,'done')]:
            for branch in ('test','other'):
                task = root/'tasks'/('2026-01-01-'+branch)
                task.mkdir(parents=True)
                (task/'README.md').write_text('---\nstatus: '+status+'\n---\n')
        (entry/'HEAD').write_text('ref: refs/heads/test\n')
        (entry/'gitdir').write_text(str(sibling/'.git'))
        (sibling/'.git').write_text('gitdir: '+str(entry))
        rows = t.local_tasks(self.folder)['rows']
        self.assertEqual({r['title']:r['closed'] for r in rows},{'2026-01-01-test':True,'2026-01-01-other':False})

    def test_private_save_conflict_and_completion(self):
        args = ['save',str(self.folder)]
        with self.assertRaises(ValueError):
            t.command(args)
        change = dict(id='', title='작성', status='진행 중', revision='new')
        with patch('sys.stdin', io.TextIOWrapper(io.BytesIO(json.dumps(change).encode()))):
            result = t.command(args+['--approve'])
        with self.assertRaises(ValueError):
            t.save(self.folder, change)
        change.update(id=result['rows'][0]['id'], revision=result['revision'], title='검토', status='완료')
        t.save(self.folder, change)
        item, = t.local_tasks(self.folder)['rows']
        self.assertTrue(item['closed'])
        self.assertEqual(item['title'], '검토')
        self.assertEqual(t.local_tasks(self.folder.parent/'other')['rows'], [])
        self.assertEqual(list(self.folder.iterdir()), [self.folder/'.git'])
        self.assertEqual(t.state_path(self.folder).stat().st_mode & 0o777, 0o600)

    def test_macos_normalized_project_name(self):
        import unicodedata
        project = self.folder.rename(self.folder.parent/'한글 프로젝트')
        decomposed = Path(unicodedata.normalize('NFD',str(project)))
        if not decomposed.exists():
            self.skipTest('정규화를 구분하는 파일 시스템')
        (project/'TODO.md').write_text('- [ ] 한글 작업')
        self.assertEqual(t.command(['list',str(decomposed)])['rows'][0]['title'],'한글 작업')

    def test_refuse_symlink_and_wrong_project(self):
        alias = self.folder.parent/'alias'
        alias.symlink_to(self.folder)
        with self.assertRaises(ValueError):
            t.command(['list',str(alias)])
        path = t.state_path(self.folder)
        path.parent.mkdir(parents=True)
        path.symlink_to(self.folder/'README.md')
        with self.assertRaises(ValueError):
            t.save(self.folder,dict(id='', title='작성', status='대기', revision='new'))
        self.assertFalse((self.folder/'README.md').exists())

    def test_github_read_only_policy_and_rollup(self):
        pr = dict(number=7,title='검토',state='OPEN',isDraft=False,mergeStateStatus='BLOCKED',mergeable='MERGEABLE',
                  reviewDecision='APPROVED',commits={'nodes':[{'commit':{'statusCheckRollup':{'state':'FAILURE'}}}]})
        repo = dict(issues=dict(totalCount=1,nodes=[dict(number=4,title='해결',state='CLOSED')]),
                    pullRequests=dict(totalCount=1,nodes=[pr]))
        args = ['github',str(self.folder),'team/example']
        with patch.object(t.network,'read_profile',return_value=('si',{'github':False})) as profile, \
             patch.object(t.network,'run',return_value=(0,json.dumps({'data':{'repository':repo}}),'')) as run:
            with self.assertRaises(ValueError):
                t.command(args)
            profile.return_value = ('personal',{'github':True})
            with self.assertRaises(ValueError):
                t.command(args[:-1]+['other/project'])
            run.assert_not_called()
            issue, review = t.command(args)['rows']
            self.assertTrue(issue['closed'])
            self.assertFalse(review['closed'])
            for status in ('APPROVED','BLOCKED','FAILURE'):
                self.assertIn(status,review['detail'])
