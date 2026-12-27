from concurrent.futures import ThreadPoolExecutor
import hashlib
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

    def test_quoted_fences_exclude_examples_from_list_and_overview(self):
        readme = self.folder/'README.md'
        example = '> ```md\n> - [ ] sample\n> ```'
        for text, expected in [
            (example, []),
            (f'- [ ] 시작\n{example}\n> - [ ] `make` 실행\n'
             '> > ~~~~md\n>> ~~~\n>> - [x] 예제\n> > ~~~~~\n'
             '>> 1. [x] 검토\n> > - [ ] 배포\n'
             '> ```\n> - [ ] 미종결 예제\n- [ ] 마침',
             [('시작', False, 1), ('`make` 실행', False, 5), ('검토', True, 10),
              ('배포', False, 11), ('마침', False, 14)]),
        ]:
            readme.write_text(text)
            rows = t.command(['list', str(self.folder)])['rows']
            self.assertEqual([(r['title'], r['closed'], r['detail']) for r in rows],
                             [(title, closed, f'README.md:{line}') for title, closed, line in expected])
            with patch.object(overview.project_check, 'inspect', return_value=dict(ready=1, required=1, commands=[])):
                result = overview.summary(self.folder)
            pending = [title for title, closed, _ in expected if not closed]
            self.assertEqual((result['tasks'], result['todos'], result['pending']), (0, len(pending), pending))

    def test_hidden_comments_are_not_task_titles_or_cached_text(self):
        (self.folder/'TODO.md').write_text('- [ ] `make` <!-- HIDDEN-A --> 실행\n'
                                           '> - [x] 검토 <!-- HIDDEN-B -->\n'
                                           '- [ ] <!-- HIDDEN-C -->\n'
                                           '- [ ] `<!-- example -->` 표시\n'
                                           '- [ ] 확인 <!-- HIDDEN-D\n  HIDDEN-E -->\n')
        (self.folder/'main.py').write_text('# TODO: 수정 <!-- HIDDEN-F -->\n')
        rows = t.local_tasks(self.folder)['rows']
        self.assertEqual([(r['title'],r['detail']) for r in rows],
                         [('`make` 실행','TODO.md:1'),('검토','TODO.md:2'),
                          ('`<!-- example -->` 표시','TODO.md:4'),('확인','TODO.md:5'),('수정','main.py:1')])
        cache = self.home/'Library/Caches/MARU WorkBench/project-tasks'
        for index in cache.glob('*.json'):
            self.assertNotIn('HIDDEN-',index.read_text())

    def test_reject_unicode_line_breaks_before_saving(self):
        revision = t.load(self.folder)[1]
        for separator in ('\u2028','\u2029','\x85'):
            with self.subTest(separator=separator), self.assertRaisesRegex(ValueError,'한 줄'):
                t.save(self.folder,dict(id='',title='가'+separator+'나',status='대기',revision=revision))
        self.assertFalse(t.state_path(self.folder).exists())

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
        t.save(self.folder, dict(id='',title='private task',status='대기',revision=t.load(self.folder)[1]))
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
        change = dict(id='', title='작성', status='진행 중', revision=t.command(['list',str(self.folder)])['revision'])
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

    def test_tasks_and_edits_follow_directory_not_reused_path(self):
        original = self.folder
        (original/'main.py').write_text('# TODO: old source')
        empty = t.command(['list', str(original)])
        first = dict(id='', title='원본', status='대기', revision=empty['revision'])
        t.save(original, first)
        before = t.command(['list', str(original)])
        edit = dict(id=before['rows'][0]['id'], title='변경', status='완료', revision=before['revision'])
        moved = original.rename(original.parent/'moved')
        (original/'.git').mkdir(parents=True)
        (original/'main.py').write_text('# TODO: new source')
        fresh = t.command(['list', str(original)])
        self.assertEqual([r['title'] for r in fresh['rows']], ['new source'])
        for stale in (first, edit):
            with self.assertRaises(ValueError):
                t.save(original, stale)
        t.save(original, dict(first, title='별개', revision=fresh['revision']))
        with patch.object(t, '_parse', wraps=t._parse) as parse:
            self.assertEqual(t.command(['list', str(moved)])['rows'], before['rows'])
            parse.assert_not_called()
        t.save(moved, edit)
        self.assertEqual([r['title'] for r in t.local_tasks(moved)['rows']], ['변경', 'old source'])
        self.assertEqual([r['title'] for r in t.local_tasks(original)['rows']], ['별개', 'new source'])
        with patch.object(overview.project_check, 'inspect', return_value=dict(ready=1, required=1, commands=[])):
            self.assertEqual(overview.summary(original)['pending'], ['별개', 'new source'])
            self.assertEqual(overview.summary(moved)['pending'], ['old source'])

    def test_concurrent_first_save_rejects_stale_writer(self):
        revision = t.load(self.folder)[1]
        def save(title):
            try:
                t.save(self.folder, dict(id='', title=title, status='대기', revision=revision))
                return title
            except ValueError:
                return None
        with ThreadPoolExecutor(max_workers=2) as pool:
            winners = [title for title in pool.map(save, ['첫째', '둘째']) if title]
        self.assertEqual(len(winners), 1)
        self.assertEqual([i['title'] for i in t.load(self.folder)[0]], winners)

    def legacy(self, title='이전 기록'):
        name = hashlib.sha256(t.portfolio.path_key(self.folder).encode()).hexdigest()+'.json'
        path = t.w.STATE.parent/'project-tasks'/name
        item = dict(id='a'*32, title=title, status='보류')
        t.runtime.write(path, json.dumps(dict(version=1, items=[item])))
        return path

    def submit(self, args, request):
        with patch('sys.stdin', io.TextIOWrapper(io.BytesIO(json.dumps(request).encode()))):
            return t.command(args)

    def test_legacy_tasks_need_review_and_explicit_target_after_move(self):
        source = self.legacy()
        original = source.read_bytes()
        moved = self.folder.rename(self.folder.parent/'moved')
        (self.folder/'.git').mkdir(parents=True)
        replacement = t.command(['list', str(self.folder)])
        self.assertEqual(replacement['rows'], [])
        self.assertIn('복구', ' '.join(replacement['notes']))
        self.assertNotIn('이전 기록', json.dumps(replacement, ensure_ascii=False))
        self.assertEqual(t.command(['list', str(moved)])['rows'], [])
        t.save(moved, dict(id='', title='기존 작업', status='대기', revision=t.load(moved)[1]))
        request = dict(originalPath=str(self.folder), revision=t.load(moved)[1])
        preview = self.submit(['preview-recovery', str(moved)], request)
        self.assertEqual([i['title'] for i in preview['rows']], ['이전 기록'])
        self.assertEqual(source.read_bytes(), original)
        request.update(legacyRevision=preview['revision'])
        with self.assertRaises(ValueError):
            self.submit(['recover', str(moved)], request)
        with self.assertRaises(ValueError):
            self.submit(['recover', str(self.folder), '--approve'], dict(request, revision=replacement['revision']))
        result = self.submit(['recover', str(moved), '--approve'], request)
        self.assertEqual([(i['title'], i['status']) for i in result['rows']], [('기존 작업', '대기'), ('이전 기록', '보류')])
        self.assertFalse(source.exists())
        backup, = source.parent.glob('*.bak')
        self.assertEqual(backup.read_bytes(), original)
        self.assertEqual(t.command(['list', str(self.folder)])['rows'], [])
        with self.assertRaises(ValueError):
            self.submit(['preview-recovery', str(moved)], dict(request, revision=result['revision']))

    def test_recovery_preview_and_restored_tasks_agree_on_completion(self):
        items = [dict(id=f'{n:032x}', title=status+' 작업', status=status)
                 for n, status in enumerate(('대기', '진행 중', '보류', '완료'))]
        t.runtime.write(t._legacy_path(self.folder), json.dumps(dict(version=1, items=items)))
        request = dict(originalPath=str(self.folder), revision=t.load(self.folder)[1])
        preview = self.submit(['preview-recovery', str(self.folder)], request)
        request['legacyRevision'] = preview['revision']
        restored = self.submit(['recover', str(self.folder), '--approve'], request)
        for result in (preview, restored):
            self.assertEqual([(r['status'], r['closed']) for r in result['rows']],
                             [('대기', False), ('진행 중', False), ('보류', False), ('완료', True)])

    def test_recovery_checks_both_revisions_and_preserves_edits(self):
        legacy = self.legacy()
        request = dict(originalPath=str(self.folder), revision=t.load(self.folder)[1])
        request['legacyRevision'] = t.recovery(self.folder, request, False)['revision']
        self.legacy('다른 창에서 변경')
        with self.assertRaises(ValueError):
            t.recovery(self.folder, request, True)
        request['legacyRevision'] = t.recovery(self.folder, request, False)['revision']
        t.save(self.folder, dict(id='', title='새 작업', status='완료', revision=request['revision']))
        with self.assertRaises(ValueError):
            t.recovery(self.folder, request, True)
        self.assertEqual(t.load(self.folder)[0][0]['title'], '새 작업')
        self.assertEqual(json.loads(legacy.read_bytes())['items'][0]['title'], '다른 창에서 변경')

    def test_only_one_destination_can_claim_legacy_tasks(self):
        self.legacy()
        other = self.folder.parent/'other'
        other.mkdir()
        requests = {}
        for target in (self.folder, other):
            request = dict(originalPath=str(self.folder), revision=t.load(target)[1])
            request['legacyRevision'] = t.recovery(target, request, False)['revision']
            requests[target] = request
        def recover(target):
            try:
                t.recovery(target, requests[target], True)
                return True
            except ValueError:
                return False
        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sum(pool.map(recover, requests)), 1)
        self.assertEqual([item['title'] for target in requests for item in t.load(target)[0]], ['이전 기록'])

    def test_failed_or_interrupted_recovery_keeps_a_resumable_original(self):
        legacy = self.legacy()
        original = legacy.read_bytes()
        request = dict(originalPath=str(self.folder), revision=t.load(self.folder)[1])
        request['legacyRevision'] = t.recovery(self.folder, request, False)['revision']
        with patch.object(Path, 'rename', side_effect=OSError), self.assertRaises(OSError):
            t.recovery(self.folder, request, True)
        self.assertEqual(legacy.read_bytes(), original)
        self.assertEqual(t.load(self.folder)[0], [])
        with patch.object(t.runtime, 'write', side_effect=OSError), self.assertRaises(OSError):
            t.recovery(self.folder, request, True)
        self.assertEqual(legacy.read_bytes(), original)
        self.assertEqual(t.load(self.folder)[0], [])
        with patch.object(t.runtime, 'write', side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            t.recovery(self.folder, request, True)
        other = self.folder.parent/'other'
        other.mkdir()
        with self.assertRaises(ValueError):
            t.recovery(other, dict(request, revision=t.load(other)[1]), False)
        request['legacyRevision'] = t.recovery(self.folder, request, False)['revision']
        t.recovery(self.folder, request, True)
        self.assertEqual([i['title'] for i in t.load(self.folder)[0]], ['이전 기록'])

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
        revision = t.load(self.folder)[1]
        path = t.state_path(self.folder)
        path.parent.mkdir(parents=True)
        path.symlink_to(self.folder/'README.md')
        with self.assertRaises(ValueError):
            t.save(self.folder,dict(id='', title='작성', status='대기', revision=revision))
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
