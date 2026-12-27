from pathlib import Path
import sqlite3
import stat
import subprocess
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

from relay_journal import Journal


class JournalTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.project = folder.name
        self.path = Path(self.project) / 'private' / 'relay.sqlite'
        self.db = Journal(self.path)
        self.sid = self.db.new(self.project, 'codex', 'openai-codex/gpt-5')['id']
        command = patch('relay_journal.subprocess.run', return_value=subprocess.CompletedProcess([], 1))
        self.git = command.start()
        self.addCleanup(command.stop)

    def totals(self):
        return {m['id']: m for m in self.db.metrics()}

    def test_private_reopen_and_link_refusal(self):
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        self.path.chmod(0o644)
        self.assertEqual(Journal(self.path).get(self.sid)['project'], self.project)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        link = self.path.with_suffix('.link')
        link.symlink_to(self.path)
        with self.assertRaises((OSError, ValueError)):
            Journal(link)

    def test_untrusted_fields_do_not_reach_disk_or_resume(self):
        marker = 'ghp_ExampleSensitiveString'
        self.db.record(self.sid, dict(event='record', summary='token: '+marker,
                                      goal='password='+marker, reasoning=marker))
        self.db.record(self.sid, dict(event='tool', name='bash', ref='../'+marker,
                                      phase='before', args=marker), blocked=True)
        self.db.record(self.sid, dict(event='failure', kind=marker, message=marker))
        self.assertNotIn(marker, self.db.context(self.sid))
        self.assertNotIn(marker.encode(), self.path.read_bytes())
        with self.assertRaises(ValueError):
            self.db.record(self.sid, dict(event='tool', project='/different', name='edit'))

    def test_parallel_tools_and_history_do_not_claim_approval(self):
        tool = dict(event='tool', phase='before', name='bash', unsafe=True)
        self.db.record(self.sid, tool, blocked=True)
        self.assertFalse(self.db.get(self.sid)['unsafe'])
        self.db.record(self.sid, tool, approved=True)
        self.db.record(self.sid, dict(tool, role='worker'))
        self.db.record(self.sid, dict(tool, phase='after'))
        self.assertTrue(self.db.get(self.sid)['unsafe'])
        self.db.record(self.sid, dict(tool, phase='failed', role='worker'))
        s = self.db.get(self.sid)
        self.assertEqual((s['approvals'], s['blocked'], s['unsafe']), (1, 1, True))
        self.assertIn('failed', self.db.context(self.sid))

    def test_success_does_not_prove_a_detached_command_has_stopped(self):
        execution = 'b'*32
        self.db.record(self.sid, dict(event='approval', execution=execution, terminal='ghostty',
                                      identity=[1,2]), approved=True)
        self.db.record(self.sid, dict(event='tool', phase='before', name='bash'), blocked=True)
        self.assertFalse(self.db.handoff(execution)['external'])
        self.db.record(self.sid, dict(event='tool', phase='before', name='bash', unsafe=True))
        self.db.record(self.sid, dict(event='tool', phase='after', name='bash', unsafe=True))
        self.db.record(self.sid, dict(event='finish', state='completed'))
        evidence = self.db.handoff(execution)
        self.assertEqual((evidence['unsafe'],evidence['external']), (0,True))
        self.db.clear(self.sid)
        with self.assertRaises(ValueError):
            self.db.handoff(execution)

    def test_recovery_is_not_claimed_by_a_child_or_failed_retry(self):
        self.db.record(self.sid, dict(event='record', goal='기능 구현', summary='도구 작업 진행 중',
                                      input=40, output=8, cacheRead=12, seconds=1.25, estimated=0.01))
        route = dict(id='claude', model='anthropic/claude-sonnet')
        with patch('relay_journal.time.time', return_value=20):
            self.db.record(self.sid, dict(event='failure', kind='limit'), route=route)
        child = dict(event='record', role='review', done=True, provider='github-copilot',
                     model='gpt-5', summary='응답 완료', input=10, goal='변경 사항 검토')
        self.db.record(self.sid, child)
        s = self.db.get(self.sid)
        self.assertEqual((s['state'], s['provider'], s['goal'], s['summary']),
                         ('interrupted', 'claude', '기능 구현', '도구 작업 진행 중'))
        self.db.record(self.sid, dict(event='record', done=False, summary='작업 중단'))
        self.assertEqual(self.totals()['codex']['recovered'], 0)
        with patch('relay_journal.time.time', return_value=25):
            self.db.record(self.sid, dict(event='record', done=True, input=20, estimated=0.02))
        self.db.record(self.sid, dict(event='finish', state='completed'))
        self.db.clear(self.sid)
        self.assertEqual(self.db.sessions(), [])
        totals = self.totals()
        c = totals['codex']
        self.assertEqual((c['interruptions'], c['transfers'], c['retries'], c['recovered'], c['downtime']),
                         (1, 1, 1, 1, 5))
        self.assertEqual((c['input'], c['output'], c['cacheRead'], c['seconds'], c['estimated']),
                         (40, 8, 12, 1.25, 0.01))
        self.assertEqual(totals['copilot']['reviewed'], 1)
        self.assertEqual(totals['claude']['completed'], 1)
        self.assertIsNone(totals['claude']['estimated'])

    def test_handoff_memo_survives_new_turns_but_rejects_sensitive_updates(self):
        self.db.record(self.sid, dict(event='approval'), approved=True)
        self.assertFalse(self.db.context(self.sid))
        self.db.record(self.sid, dict(event='memo', goal='로그인 화면 수정', summary='접근성 검토 필요'))
        self.db.record(self.sid, dict(event='record', goal='기능 구현', summary='도구 작업 진행 중'))
        with self.assertRaises(ValueError):
            self.db.record(self.sid, dict(event='memo', goal='password=test-only', summary='덮어쓰기'))
        self.assertEqual(self.db.sessions()[0]['summary'], '접근성 검토 필요')
        context = self.db.context(self.sid)
        for expected in ('로그인 화면 수정', '접근성 검토 필요', '도구 작업 진행 중', 'approval'):
            self.assertIn(expected, context)
        self.assertNotIn(b'test-only', self.path.read_bytes())
        self.db.record(self.sid, dict(event='memo', summary='', goal=''))
        self.assertEqual(self.db.sessions()[0]['summary'], '도구 작업 진행 중')

    def test_secret_memo_spellings_rejected_on_write_and_filtered_on_legacy_read(self):
        safe = unicodedata.normalize('NFD', '다음 검사')
        self.db.record(self.sid, dict(event='memo', goal=safe, summary='이전 요약'))
        for label in ('비밀번호: ', '토큰：', '토큰＝'):
            for spelling in (label, unicodedata.normalize('NFD', label),
                             label[:1] + unicodedata.normalize('NFD', label[1:])):
                marker = spelling + '합성예시'
                for field in ('goal', 'summary'):
                    with self.subTest(field=field, marker=marker), self.assertRaises(ValueError):
                        self.db.record(self.sid, {'event':'memo', field:marker})
        self.assertNotIn('합성예시'.encode(), self.path.read_bytes())
        self.assertEqual(self.db.get(self.sid)['goal'], safe)
        self.assertEqual(self.db.sessions()[0]['summary'], '이전 요약')

        with self.db._db(True) as db:
            db.execute('UPDATE sessions SET memoGoal=?,memoSummary=?,goal=?,summary=? WHERE id=?',
                       (unicodedata.normalize('NFD','비밀번호: 합성예시'), '토큰：합성예시',
                        '오류 수정', '도구 작업 진행 중', self.sid))
        saved = self.db.get(self.sid)
        self.assertEqual((saved['memoGoal'],saved['memoSummary']), ('',''))
        self.assertEqual(self.db.sessions()[0]['summary'], '도구 작업 진행 중')
        self.assertNotIn('합성예시', str(saved))
        self.assertEqual(self.db.context(self.sid), '')
        with self.db._db(True) as db:
            db.execute('UPDATE sessions SET memoGoal=? WHERE id=?', (safe, self.sid))
        self.assertEqual(self.db.sessions()[0]['summary'], safe)
        context = self.db.context(self.sid)
        self.assertIn(safe, context)
        self.assertNotIn('합성예시', context)

    def test_resume_distinguishes_previous_and_current_tree(self):
        def status(head, filename):
            data = (f'# branch.oid {head}\0# branch.head hidden\0'
                    f'1 .M N... 100644 100644 100644 abc def {filename}\0? .env\0')
            return subprocess.CompletedProcess([], 0, stdout=data.encode())

        self.assertEqual(self.db.context(self.sid), '')
        self.git.side_effect = [status('a'*40, 'src/previous file.py'), status('b'*40, 'current.py')]
        self.db.record(self.sid, dict(event='finish', state='interrupted'))
        context = Journal(self.path).context(self.sid)
        for expected in ('a'*40, 'b'*40, 'src/previous file.py', 'current.py'):
            self.assertIn(expected, context)
        for excluded in ('hidden', '.env'):
            self.assertNotIn(excluded, context)

    def test_checkpoint_opt_out_keeps_only_aggregate_after_finish(self):
        sid = self.db.new(self.project, 'local', 'maru-local/brain-uncensored', False)['id']
        self.db.record(sid, dict(event='record', summary='응답 완료', done=True, input=88))
        self.assertEqual(self.db.context(sid), '')
        self.assertNotIn(sid, [s['id'] for s in self.db.sessions()])
        self.db.record(sid, dict(event='finish', state='completed'))
        with self.assertRaises(ValueError):
            self.db.get(sid)
        self.assertEqual(self.totals()['local']['input'], 88)
        self.assertEqual(self.totals()['local']['models'], [
            dict(model='maru-local/brain-uncensored', runs=1, completed=1, input=88,
                 output=0, cacheRead=0, seconds=0)])
        self.db.discard(sid)
        self.db.discard(self.sid)
        self.assertEqual(self.db.get(self.sid)['project'], self.project)
        self.git.assert_not_called()

    def test_provider_upgrade_keeps_previous_checkpoint_and_model_totals(self):
        self.db.record(self.sid, dict(event='record', done=True, input=4))
        with sqlite3.connect(self.path) as db:
            db.execute("DELETE FROM totals WHERE id IN ('meta','nvidia','antigravity')")
            db.execute('PRAGMA user_version=2')
        db.close()
        self.db = Journal(self.path)
        self.db.record(self.sid, dict(event='record', role='review', provider='meta',
                                      model='muse-spark-1.3', done=True, input=5))
        self.db.record(self.sid, dict(event='record', role='worker', provider='nvidia',
                                      model='nvidia/llama-3.1-nemotron-70b-instruct', done=True, input=6))
        metrics = self.totals()
        self.assertEqual(self.db.get(self.sid)['provider'], 'codex')
        self.assertEqual(metrics['codex']['input'], 4)
        self.assertEqual(metrics['meta']['input'], 5)
        self.assertEqual(metrics['nvidia']['models'][0]['model'], 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct')

    def test_multiple_models_roll_up_independently_of_clear(self):
        for model in ('gpt-5', 'gpt-5-mini', 'gpt-5'):
            self.db.record(self.sid, dict(event='record', provider='openai-codex', model=model,
                                          input=4, cacheRead=2, output=3, seconds=0.5, done=True))
        self.db.clear(self.sid)
        usage = self.totals()['codex']
        self.assertEqual(usage['runs'], 3)
        self.assertEqual(usage['models'][0], dict(model='openai-codex/gpt-5', runs=2,
                         completed=2, input=8, cacheRead=4, output=6, seconds=1))
        self.assertEqual(usage['models'][1]['model'], 'openai-codex/gpt-5-mini')

    def test_bad_usage_does_not_replace_unknown_cost_with_zero_or_hide_other_models(self):
        for model in ('gpt-5', 'gpt-5-mini'):
            self.db.record(self.sid, dict(event='record', provider='openai-codex', model=model,
                                          input=4, estimated=0.5))
        with self.db._db(True) as db:
            db.execute("UPDATE totals SET estimated=1e999 WHERE id='codex'")
            db.execute("UPDATE models SET seconds=1e999 WHERE model='openai-codex/gpt-5'")
            db.execute("INSERT INTO history VALUES('codex',1e999,50)")
            db.execute("INSERT INTO history VALUES('codex',20,0)")
        usage = self.totals()['codex']
        self.assertIsNone(usage['estimated'])
        self.assertEqual(usage['input'],8)
        self.assertEqual([m['model'] for m in usage['models']],['openai-codex/gpt-5-mini'])
        self.assertEqual(usage['history'],[dict(at=20,remaining=0)])

    def test_later_deltas_cannot_reconstruct_a_damaged_estimate(self):
        event = dict(event='record',input=4,output=3,estimated=0.25)
        self.db.record(self.sid,event)
        self.db.record(self.sid,event)
        self.assertEqual(self.totals()['codex']['estimated'],0.5)
        for value in ("CAST(x'ff' AS TEXT)","x'3130'","-0.25"):
            with self.db._db(True) as db:
                db.execute(f"UPDATE totals SET estimated={value} WHERE id='codex'")
            for _ in range(2):
                self.db.record(self.sid,event)
                self.assertIsNone(self.totals()['codex']['estimated'],value)
        usage = self.totals()['codex']
        self.assertEqual((usage['runs'],usage['input'],usage['output']),(8,32,24))

    def test_bad_provider_and_model_counters_remain_unknown_across_deltas(self):
        event = dict(event='record',input=48,output=12,cacheRead=7,estimated=0.25,seconds=1.25)
        self.db.record(self.sid,event)
        for invalid in ("CAST(x'ff' AS TEXT)","x'31'","-1","NULL","1.5","1e999"):
            with self.db._db(True) as db:
                for table in ('totals','models'):
                    db.execute(f"UPDATE {table} SET input={invalid},output={invalid} WHERE id='codex'")
            for _ in range(2):
                self.db.record(self.sid,dict(event,input=2,output=1))
                provider = self.totals()['codex']
                for row in (provider,provider['models'][0]):
                    self.assertIsNone(row['input'],invalid)
                    self.assertIsNone(row['output'],invalid)
                    self.assertEqual(row['cacheRead'],row['runs']*7)
                    self.assertEqual(row['seconds'],row['runs']*1.25)
        self.assertEqual((provider['runs'],provider['estimated']),(13,3.25))
        with self.db._db(True) as db:
            db.execute("UPDATE models SET cacheRead=x'ff'")
        self.db.record(self.sid,event)
        provider = self.totals()['codex']
        self.assertEqual(provider['cacheRead'],98)
        self.assertIsNone(provider['models'][0]['cacheRead'])

    def test_snapshot_deduplication_and_unknown_remaining(self):
        for at, remaining in [(20, 10), (10, 40), (20, 0), (30, None)]:
            self.db.metrics(dict(at=at, accounts=[dict(id='codex', remaining=remaining)]))
        self.assertEqual(self.totals()['codex']['history'],
                         [dict(at=10, remaining=40), dict(at=20, remaining=0), dict(at=30, remaining=None)])


if __name__ == '__main__':
    unittest.main()
