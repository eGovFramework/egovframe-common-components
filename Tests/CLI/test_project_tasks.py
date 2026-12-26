import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import project_tasks as t
import project_overview as overview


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

    def test_source_versions_distinguish_movement_from_line_reuse(self):
        path = self.folder/'main.py'
        text = 'private = 1\n# TODO: verify\npass\n'
        path.write_text(text)
        def item():
            return t.local_tasks(self.folder)['rows'][0]
        first = item()
        self.assertEqual(first, item())
        path.write_text('\n'+text)
        moved = item()
        self.assertNotEqual(first['fileRevision'], moved['fileRevision'])
        self.assertNotEqual(first['id'], moved['id'])
        self.assertEqual(first['contextHash'], moved['contextHash'])
        path.write_text(text.replace('private = 1', 'private = 2'))
        reused = item()
        self.assertEqual(first['id'], reused['id'])
        self.assertNotEqual(first['contextHash'], reused['contextHash'])
        self.assertNotIn('private', json.dumps(reused))

    def test_spec_tasks_exclude_bundles_and_nested_repositories(self):
        plan = self.folder/'specs/007-issue-7/tasks.md'
        plan.parent.mkdir(parents=True)
        plan.write_text('- [ ] T001 배포 준비\n- [x] T002 설치\n```\n- [ ] 예시\n```')
        for child in ('Dependencies/private', 'other', 'Preview.app/Contents/Resources'):
            folder = self.folder/child
            folder.mkdir(parents=True)
            (folder/'TODO.md').write_text('- [ ] 다른 작업')
        (self.folder/'Dependencies/private/.git').mkdir()
        (self.folder/'other/.git').write_text('gitdir: ../elsewhere')
        for _ in range(2):
            rows = t.local_tasks(self.folder)['rows']
            self.assertEqual([(r['source'], r['title'], r['closed']) for r in rows],
                             [('Spec Kit', 'T001 배포 준비', False), ('Spec Kit', 'T002 설치', True)])
            self.assertEqual(rows[0]['detail'], 'specs/007-issue-7/tasks.md:1')
        with patch.object(overview.project_check, 'inspect', return_value=dict(ready=1, required=1, commands=[])):
            result = overview.summary(self.folder)
        self.assertEqual((result['tasks'], result['todos'], result['pending']), (1, 0, ['T001 배포 준비']))

    def test_overview_index_updates_only_changed_files(self):
        first = self.folder/'main.py'
        first.write_text('secret = "not part of the match"\n# TODO: before')
        other = self.folder/'README.md'
        other.write_text('- [ ] second')
        blank = self.folder/'blank.swift'
        blank.write_text('let a = 1')
        (self.folder/'bad.py').write_bytes(b'\xff')
        with patch.object(overview.project_check, 'inspect', return_value=dict(ready=1, required=1, commands=[])):
            self.assertEqual(overview.summary(self.folder)['pending'], ['second', 'before'])
        with patch.object(t, '_parse', wraps=t._parse) as parse:
            rows = t.command(['list',str(self.folder)])['rows']
            self.assertEqual([r['title'] for r in rows], ['second', 'before'])
            self.assertIn('1개 제외', t.local_tasks(self.folder)['notes'][0])
            parse.assert_not_called()
            old = first.stat()
            first.write_text('secret = "not part of the match"\n# TODO: after!')
            os.utime(first, ns=(old.st_atime_ns, old.st_mtime_ns))
            self.assertEqual(t.local_tasks(self.folder)['rows'][1]['title'], 'after!')
            self.assertEqual(parse.call_count, 1)
            first.rename(self.folder/'renamed.py')
            other.unlink()
            (self.folder/'new.py').write_text('# FIXME: added')
            self.assertEqual([r['detail'] for r in t.local_tasks(self.folder)['rows']],
                             ['new.py:1', 'renamed.py:2'])
            self.assertEqual(parse.call_count, 3)
            blank.write_text('// TODO: now visible')
            (self.folder/'renamed.py').unlink()
            (self.folder/'renamed.py').symlink_to(self.folder/'new.py')
            self.assertEqual([r['title'] for r in t.local_tasks(self.folder)['rows']], ['now visible','added'])
            self.assertEqual(parse.call_count, 4)

    def test_private_bounded_index_and_purge(self):
        cache = self.home/'Library/Caches/MARU WorkBench/project-tasks'
        self.assertEqual(t.command(['purge-cache']), {})
        (self.folder/'main.py').write_text('unrelated_secret = 123\n# TODO: next')
        t.save(self.folder, dict(id='',title='private task',status='대기',revision='new'))
        rows = t.local_tasks(self.folder)['rows']
        index, = cache.glob('*.json')
        self.assertEqual(cache.stat().st_mode & 0o777, 0o700)
        self.assertEqual(index.stat().st_mode & 0o777, 0o600)
        data = index.read_bytes()
        for value in (b'unrelated_secret', b'private task', b'main.py', os.fsencode(self.folder)):
            self.assertNotIn(value, data)
        index.write_bytes(b'corrupt')
        self.assertEqual(t.local_tasks(self.folder)['rows'], rows)
        self.assertNotEqual(index.read_bytes(), b'corrupt')
        unrelated = cache/'other.json'
        unrelated.write_text('keep')
        link = cache/('a'*64+'.json')
        link.symlink_to(unrelated)
        for i in range(35):
            (cache/(f'{i:064x}.json')).touch(mode=0o600)
        (self.folder/'main.py').write_text('# TODO: changed')
        t.local_tasks(self.folder)
        self.assertLessEqual(len(list(cache.glob('*.json'))), 34)
        self.assertEqual(t.command(['purge-cache']), {})
        self.assertEqual(set(cache.iterdir()), {link, unrelated})
        self.assertEqual(unrelated.read_text(), 'keep')
        self.assertEqual(t.load(self.folder)[0][0]['title'], 'private task')

    def test_index_directory_redirect_refused(self):
        (self.home/'Library').mkdir()
        (self.home/'Library/Caches').symlink_to(self.folder)
        (self.folder/'main.py').write_text('# TODO: visible')
        self.assertEqual(t.local_tasks(self.folder)['rows'][0]['title'], 'visible')
        self.assertFalse((self.folder/'MARU WorkBench').exists())
        with self.assertRaises(OSError):
            t.command(['purge-cache'])

    def test_cached_limits_count_unchanged_files(self):
        (self.folder/'huge.py').write_bytes(b' '*(1024*1024+1))
        (self.folder/'many.py').write_text('# TODO: item\n'*2501)
        first = t.local_tasks(self.folder)
        self.assertEqual(len(first['rows']), 2500)
        self.assertEqual(t.local_tasks(self.folder), first)
        (self.folder/'many.py').unlink()
        result = t.local_tasks(self.folder)
        self.assertEqual(result['rows'], [])
        self.assertIn('1개 제외', result['notes'][0])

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
