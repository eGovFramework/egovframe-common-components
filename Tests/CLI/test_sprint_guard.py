from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

import relay
import sprint_guard
import test_relay


class SprintInput(unittest.TestCase):
    def test_timeline_reports_bad_utf8_and_surrogates_without_exposing_codec_errors(self):
        with tempfile.TemporaryDirectory() as home:
            for request in (b'{"project":"\xff"}', br'{"project":"/tmp/\ud800"}', br'{"project":"/tmp/\udcff"}'):
                with self.subTest(request=request):
                    result = subprocess.run([sys.executable, '-I', '-B', sprint_guard.__file__, 'timeline'],
                                            input=request, capture_output=True, env={'HOME': home, 'PATH': '/usr/bin:/bin'})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, b'')
                    self.assertRegex(result.stderr.decode(), r'^프로젝트[^\n]*확인하세요\.\n$')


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

    def finish(self, state):
        sid = self.launch()
        self.db.record(sid, dict(event='memo', goal=state + ' 목표', summary=state + ' 요약'))
        self.db.record(sid, dict(event='finish', state=state))
        return sid

    def checkpoints(self):
        return sprint_guard.main('checkpoints', self.request)

    def test_timeline_and_approval_use_registered_spelling_only_for_the_same_directory(self):
        alias = unicodedata.normalize('NFD', self.project)
        request = dict(self.request, project=alias)
        if not Path(alias).exists():
            Path(alias).mkdir()
            for action in ('timeline', 'plan', 'checkpoints'):
                with self.subTest(action=action), self.assertRaisesRegex(ValueError, '등록된'):
                    sprint_guard.main(action, request)
            return
        plan = sprint_guard.main('plan', request)
        sprint_guard.main('launch', dict(self.request, token=plan['token']))
        timeline = sprint_guard.main('timeline', self.request)
        self.assertTrue(timeline)
        self.assertEqual([r['id'] for r in sprint_guard.main('timeline', request)], [timeline[0]['id']])

    def test_invalid_project_path_is_rejected_before_history_or_approval(self):
        for invalid in ('\0', '\ud800', '\udcff'):
            project = self.project + invalid
            for action in ('timeline', 'focus-run', 'checkpoints', 'plan'):
                with self.subTest(action=action, invalid=invalid), self.assertRaisesRegex(ValueError, '프로젝트'):
                    sprint_guard.main(action, dict(self.request, project=project))
            with self.assertRaisesRegex(ValueError, '프로젝트'):
                sprint_guard.repository(project)
            with self.assertRaisesRegex(ValueError, '프로젝트'):
                sprint_guard.checkpoints(project)
        self.assertFalse(self.db.sessions())

    def test_replaced_project_sees_only_its_own_checkpoints(self):
        root = Path(self.project)
        (root/'original.txt').write_text('original')
        old = {self.finish(state): state for state in ('completed', 'interrupted')}
        original = self.checkpoints()
        self.assertCountEqual([row['id'] for row in original], old)
        for row in original:
            self.assertEqual(row['goal'], old[row['id']] + ' 목표')
            self.assertEqual(row['summary'], old[row['id']] + ' 요약')
            self.assertEqual(row['files'], ['? original.txt'])
        moved = root.rename(root.with_name('original'))
        root.mkdir()
        self.assertEqual(self.checkpoints(), [])
        self.git('init', '-b', 'main')
        self.git('commit', '-m', 'other', '--allow-empty')
        new = self.finish('completed')
        self.assertEqual([row['id'] for row in self.checkpoints()], [new])
        root.rename(root.with_name('replacement'))
        moved.rename(root)
        self.assertEqual(self.checkpoints(), original)

    def test_bad_metadata_is_isolated_without_rewriting_history(self):
        (Path(self.project)/'change.py').touch()
        self.finish('completed')
        self.finish('interrupted')
        original = self.checkpoints()
        self.assertEqual({row['goal'] for row in original}, {'completed 목표', 'interrupted 목표'})
        for row in original:
            sid = row['id']
            valid = [other for other in original if other['id'] != sid]
            path = relay.ROOT/sid/'scope.json'
            scope = relay.read(path)
            path.unlink()
            self.assertEqual(self.checkpoints(), valid)
            for bad in ([], {}, dict(scope, project='elsewhere'), dict(scope, identity=None),
                        dict(scope, identity=list(map(float, scope['identity'])))):
                with self.subTest(goal=row['goal'], scope=bad):
                    relay.store(path, bad)
                    self.assertEqual(self.checkpoints(), valid)
            relay.store(path, scope)
            with self.db._db() as conn:
                saved = conn.execute('SELECT repo FROM sessions WHERE id=?', (sid,)).fetchone()[0]
            for bad in (None, '{', '[]', 'null', '{"HEAD":"abc"}', '{"files":null}',
                        '{"files":"change.py"}', '{"files":["? change.py",42]}', '{"files":["? .env"]}'):
                with self.subTest(goal=row['goal'], repo=bad):
                    with self.db._db(True) as conn:
                        conn.execute('UPDATE sessions SET repo=? WHERE id=?', (bad, sid))
                    self.assertEqual(self.checkpoints(), valid)
                    with self.db._db() as conn:
                        self.assertEqual(conn.execute('SELECT repo FROM sessions WHERE id=?', (sid,)).fetchone()[0], bad)
            with self.db._db(True) as conn:
                conn.execute('UPDATE sessions SET repo=? WHERE id=?', (saved, sid))
            self.assertEqual(self.checkpoints(), original)

    def test_invalid_utf8_in_a_newer_memo_does_not_hide_a_valid_checkpoint(self):
        self.finish('completed')
        valid = self.checkpoints()
        sid = self.finish('interrupted')
        with self.db._db(True) as conn:
            conn.execute("UPDATE sessions SET memoSummary=CAST(x'ff' AS TEXT) WHERE id=?", (sid,))
        self.assertEqual(self.checkpoints(), valid)
        with self.db._db() as conn:
            raw = conn.execute('SELECT typeof(memoSummary),hex(memoSummary) FROM sessions WHERE id=?', (sid,))
            self.assertEqual(tuple(raw.fetchone()), ('text','FF'))

    def test_legacy_sensitive_memos_fall_back_to_safe_checkpoint_fields(self):
        sid = self.finish('interrupted')
        with self.db._db(True) as conn:
            conn.execute("""UPDATE sessions SET memoGoal=?,memoSummary=?,goal=?,summary=? WHERE id=?""",
                         ('비밀번호: 합성예시', '토큰：합성예시', '오류 수정', '작업 중단', sid))
        row, = self.checkpoints()
        self.assertEqual((row['goal'], row['summary']), ('오류 수정', '작업 중단'))
        self.assertNotIn('합성예시', str(row))

    def test_missing_git_snapshot_is_readable_but_redirected_receipts_are_not(self):
        sid = self.finish('completed')
        with self.db._db(True) as conn:
            conn.execute("UPDATE sessions SET repo='{}' WHERE id=?", (sid,))
        record, = self.checkpoints()
        self.assertEqual((record['id'], record['files']), (sid, []))
        folder = relay.ROOT/sid
        moved = folder.rename(relay.ROOT/'moved')
        folder.symlink_to(moved)
        self.assertEqual(self.checkpoints(), [])
        folder.unlink()
        moved.rename(folder)
        path = folder/'scope.json'
        saved = path.rename(folder/'saved.json')
        path.symlink_to(saved)
        self.assertEqual(self.checkpoints(), [])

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
