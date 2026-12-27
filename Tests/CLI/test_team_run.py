import concurrent.futures
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/CLI'))
import team_run as team
import team_run_agensh as lab


class HermesProfile(unittest.TestCase):
    def test_empty_requires_exact_hermes_status_without_other_rows(self):
        from team_run_hermes import empty_profile
        text="No scheduled jobs in profile 'qa'.\nCreate one with 'hermes cron create' or the /cron command in chat."
        self.assertTrue(empty_profile(text))
        self.assertFalse(empty_profile(text+'\nactive: true'))
        self.assertFalse(empty_profile(''))
        self.assertFalse(empty_profile('No scheduled jobs'))


class TeamRun(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        old = team.ROOT
        self.addCleanup(setattr, team, 'ROOT', old)
        team.ROOT = Path(temp.name)/'store'
        self.project = Path(temp.name)/'repo'
        self.project.mkdir()
        (self.project/'sample.md').write_text('public sample\n')
        for command in (['init', '-q'], ['add','sample.md'], ['-c','user.name=Test','-c','user.email=test@example.invalid','commit','-q','-m','base']):
            team.git(self.project, *command)
        with team.transaction() as s:
            team.reconcile(s, [])
            self.transfer(s, 'team')
            run = team.register(s, dict(project=str(self.project),model='local',slots=4,concurrent=2,budget=2,reserve=1,rate=1,
                                        start=team.now(),expires=team.now()+600,retry=1,mode='auto',alerts=False,
                                        tasks=[dict(kind='docs',path='sample.md')]))
            self.approval = dict(actor='user',revision=run['revision'],baseSHA=run['baseSHA'],runID=run['runID'])
            team.control(s, 'approve', self.approval)

    def transfer(self, state, owner):
        row = state['schedules']['queue']
        team.control(state, 'handover', dict(actor='user', kind='queue', id=row['id'], last=row['last'],
                                             revision=row['revision'], owner=owner, stopped=True))

    def ledger(self, data=None):
        with closing(sqlite3.connect(team.ROOT / 'team.sqlite')) as db:
            if data is not None:
                db.execute('UPDATE ledger SET data=? WHERE id=1', (json.dumps(data, indent=2),))
                db.commit()
            return db.execute('SELECT data FROM ledger WHERE id=1').fetchone()[0]

    def test_generation_requires_an_integer_before_mutating_a_task(self):
        with team.transaction() as state:
            run = state['runs'][0]
            task = run['tasks'][0]
            request = dict(self.approval, revision=run['revision'], taskID=task['taskID'])
            for generation, status, actions in ((0, 'waiting', ('cancel',)), (1, 'claimed', ('cancel',)),
                                                (1, 'cancelled', ('retry',)), (1, 'review', ('accept', 'reject'))):
                task.update(generation=generation, status=status, leaseUntil=team.now()+60, reviewer='하루')
                for action in actions:
                    for value in (bool(generation), float(generation)):
                        with self.subTest(action=action, value=value), self.assertRaisesRegex(ValueError, '세대'):
                            team.control(state, action, dict(request, generation=value))
                self.assertEqual((task['generation'], task['status']), (generation, status))
            team.control(state, 'reject', dict(request, generation=1))
            self.assertEqual(task['status'], 'failed')

    def test_cancel_at_generation_limit_preserves_sibling_and_rejects_reassignment(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        job = run['tasks'][0]
        job['generation'] = sys.maxsize
        sibling = dict(job, taskID='other', path='other.md', generation=0)
        run['tasks'].append(sibling)
        self.ledger(data)
        request = dict(self.approval, revision=run['revision'], taskID=job['taskID'], generation=sys.maxsize)
        team.dispatch('cancel', request)
        board = team.dispatch('status', {})
        self.assertFalse(board.get('readOnly'))
        cancelled, other = board['runs'][0]['tasks']
        self.assertEqual((cancelled['status'], cancelled['generation']), ('cancelled', sys.maxsize))
        self.assertEqual(other, sibling)
        with team.transaction() as state:
            with self.assertRaisesRegex(ValueError, '세대'):
                team.control(state, 'retry', request)
            self.assertEqual(team.claim(state, 4)[1]['taskID'], sibling['taskID'])

    def test_retry_requires_space_for_the_next_claim(self):
        with team.transaction() as state:
            run = state['runs'][0]
            task = run['tasks'][0]
            task.update(status='failed', generation=sys.maxsize - 1)
            request = dict(self.approval, revision=run['revision'], taskID=task['taskID'])
            with self.assertRaisesRegex(ValueError, '세대'):
                team.control(state, 'retry', dict(request, generation=task['generation']))
            self.assertEqual((task['status'], task['generation']), ('failed', sys.maxsize - 1))
            task['generation'] = sys.maxsize - 2
            team.control(state, 'retry', dict(request, generation=task['generation']))
            self.assertEqual(team.claim(state, 4)[1]['generation'], sys.maxsize)

    def test_claim_never_reserves_cost_for_an_exhausted_generation(self):
        with team.transaction() as state:
            state['runs'][0]['tasks'][0]['generation'] = sys.maxsize
            self.assertIsNone(team.claim(state, 4))
        with team.transaction() as state:
            run = state['runs'][0]
            task = run['tasks'][0]
            self.assertEqual((run['spent'], run['dailySpent'], task['cost'], task['attempt']), (0, 0, 0, 0))
            self.assertEqual((task['status'], task['generation']), ('hold', sys.maxsize))
            self.assertFalse(team.pending(state))

    def test_final_generation_worker_is_fenced_on_revocation_or_expiry(self):
        data = json.loads(self.ledger())
        data['runs'][0]['tasks'][0]['generation'] = sys.maxsize - 1
        for action in ('pause', 'expire'):
            with self.subTest(action=action):
                self.ledger(data)
                with team.transaction() as state:
                    run, task = team.claim(state, 4)
                    self.assertEqual(task['generation'], sys.maxsize)
                with team.transaction() as state:
                    if action == 'pause':
                        team.control(state, action, dict(self.approval, revision=run['revision']))
                    else:
                        state['runs'][0]['tasks'][0]['leaseUntil'] = 0
                board = team.dispatch('status', {})
                self.assertFalse(board.get('readOnly'))
                current = board['runs'][0]['tasks'][0]
                self.assertEqual((current['status'], current['generation'], current['leaseUntil']), ('hold', sys.maxsize, 0))
                with team.transaction() as state:
                    with self.assertRaises(team.Paused):
                        team.fenced(state, run, task)
                    if action == 'pause':
                        with self.assertRaisesRegex(ValueError, '배정 가능한 작업'):
                            team.control(state, 'approve', dict(self.approval, revision=state['runs'][0]['revision']))

    def test_equivalent_git_paths_and_legacy_reservations(self):
        nfc = '가이드.md'
        nfd = unicodedata.normalize('NFD', nfc)
        (self.project/nfc).write_text('first')
        distinct = not (self.project/nfd).exists()
        if distinct:
            (self.project/nfd).write_text('second')
        team.git(self.project, 'add', '-A')
        team.git(self.project, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'guide')
        with team.transaction() as state:
            original = state['runs'][0]
            team.control(state, 'pause', dict(self.approval, revision=original['revision']))
            request = dict(original, budget=5, daily=5, tasks=[dict(kind='docs', path=p) for p in (nfc, nfd)])
            if not distinct:
                with self.assertRaisesRegex(ValueError, '중복'):
                    team.register(state, request)
                request['tasks'].pop()
            run = team.register(state, request)
            team.control(state, 'approve', dict(actor='user', revision=run['revision'], runID=run['runID'], baseSHA=run['baseSHA']))
            team.claim(state, 4)
            if not distinct:
                run['tasks'].append(dict(original['tasks'][0], taskID='legacy', status='waiting', path=nfd))
        with team.transaction() as state:
            run = state['runs'][0]
            result = team.claim(state, 4)
            if distinct:
                self.assertEqual(result[1]['path'], nfd)
                self.assertEqual(run['spent'], 2)
            else:
                self.assertIsNone(result)
                self.assertFalse(run['approved'])
                self.assertEqual((run['spent'], run['dailySpent'], run['tasks'][1]['cost']), (1, 1, 0))
                with self.assertRaisesRegex(ValueError, '중복'):
                    team.control(state, 'approve', dict(actor='user', revision=run['revision'], runID=run['runID'], baseSHA=run['baseSHA']))

    def test_project_aliases_cannot_overlap_after_restart_or_block_another_repository(self):
        first = self.project.parent/'가이드'
        other = self.project.parent/unicodedata.normalize('NFD', first.name)
        team.git(self.project, 'clone', '-q', '.', str(first))
        distinct = not other.exists()
        if distinct:
            team.git(self.project, 'clone', '-q', '.', str(other))
        with team.transaction() as state:
            original = state['runs'][0]
            for path in (first, other):
                run = team.register(state, dict(original, project=str(path)))
                approval = dict(actor='user', revision=run['revision'], runID=run['runID'], baseSHA=run['baseSHA'])
                if path == other and not distinct:
                    with self.assertRaisesRegex(ValueError, '같은 프로젝트'):
                        team.control(state, 'approve', approval)
                    run['approved'] = True  # An overlapping contract saved by a previous release.
                    run.pop('identity')
                else:
                    team.control(state, 'approve', approval)
        with team.transaction() as state:
            self.assertEqual(team.claim(state, 4)[0]['runID'], self.approval['runID'])
            aliases = state['runs'][:2]
            if distinct:
                self.assertEqual(team.claim(state, 4)[0]['runID'], aliases[1]['runID'])
                self.assertTrue(all(r['approved'] for r in aliases))
            else:
                self.assertIsNone(team.claim(state, 4))
                self.assertTrue(all(not r['approved'] and not r['spent'] for r in aliases))

    def test_bad_spent_preserves_other_contract_and_history_without_recovery_or_execution(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        run['day'] = '2000-01-01'
        data['runs'].insert(0, dict(run, runID='broken', spent='1'))
        data['briefing'] = [team.briefing(run)]
        data['handoffs'] = {'private': {}}
        original = self.ledger(data)
        board = team.dispatch('status', {})
        self.assertTrue(board['readOnly'])
        self.assertIn('차단', board['notice'])
        self.assertEqual([r['runID'] for r in board['runs']], [run['runID']])
        self.assertEqual(board['events'], data['events'])
        self.assertEqual(board['briefing'], data['briefing'])
        self.assertNotIn('handoffs', board)
        self.assertNotIn('identity', board['runs'][0])
        self.assertEqual(board['currentBriefing'], [])
        with patch.object(team, 'start') as start, patch.object(team, 'launch_agent') as launch, patch.object(team, 'hermes') as hermes:
            for action, args in (('wake', dict(self.approval, revision=run['revision'])), ('resume', {}),
                                 ('persist', {'enable': True}), ('hermes', {})):
                with self.subTest(action=action), self.assertRaisesRegex(ValueError, '기록'):
                    team.dispatch(action, dict(args, actor='user'))
            start.assert_not_called()
            launch.assert_not_called()
            hermes.assert_not_called()
        self.assertFalse(team.authorized(board, board['runs'][0]))
        with patch.object(team, 'pending', return_value=False), self.assertRaisesRegex(ValueError, '기록'):
            team.serve()
        self.assertEqual(self.ledger(), original)

    def test_bad_jobs_do_not_poison_siblings_or_incremental_events(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        job = run['tasks'][0]
        run['tasks'].extend([dict(job, taskID='bad-cost', cost='oops'), dict(job, taskID='bad-state', status=False),
                             dict(job, taskID='bad-type', cost=True), dict(job, taskID='overflow', generation=2**63)])
        expected = data['events'][1:]
        data['events'].insert(-1, dict(data['events'][0], seq='broken'))
        original = self.ledger(data)
        board = team.dispatch('status', {'since': data['events'][0]['seq']})
        self.assertEqual(board['runs'][0]['tasks'], [job])
        self.assertEqual(board['events'], expected)
        self.assertTrue(board['readOnly'])
        with self.assertRaisesRegex(ValueError, '기록'):
            team.dispatch('pause', dict(self.approval, revision=run['revision']))
        self.assertEqual(self.ledger(), original)

    def test_duplicate_contract_or_job_ids_block_cancellation_without_rewriting_the_ledger(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        job = run['tasks'][0]
        cancel = dict(actor='user',runID=run['runID'],taskID=job['taskID'],generation=job['generation'],
                      revision=run['revision'])
        other = dict(job,taskID='b'*32,path='other.md')
        for kind,runs in (
                ('same task',[dict(run,tasks=[job,dict(job),other])]),
                ('another run',[run,dict(run,runID='c'*32,tasks=[dict(job,path='elsewhere.md'),other])]),
                ('same run',[run,dict(run,tasks=[other])])):
            with self.subTest(kind=kind):
                original = self.ledger(dict(data,runs=runs))
                board = team.dispatch('status',{})
                self.assertTrue(board['readOnly'])
                self.assertIn('차단',board['notice'])
                self.assertEqual(board['events'],data['events'])
                self.assertEqual([r['runID'] for r in board['runs']],list(dict.fromkeys(r['runID'] for r in runs)))
                visible = [t for r in board['runs'] for t in r['tasks']]
                self.assertEqual(visible,[job] if kind=='same run' else [job,other])
                with self.assertRaisesRegex(ValueError,'팀 실행 기록'):
                    team.dispatch('cancel',dict(cancel))
                self.assertEqual(self.ledger(),original)
        self.ledger(dict(data,runs=[dict(run,tasks=[job,other])]))
        board = team.dispatch('cancel',cancel)
        self.assertFalse(board.get('readOnly'))
        self.assertEqual([t['status'] for t in board['runs'][0]['tasks']],['cancelled','waiting'])

    def test_cursor_mismatch_never_replays_events_or_recovers_expired_approval(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        run['expires'] = 0
        events = data['events'][:2]
        for cursor, history in ((1, events), (3, events), (1, []), (sys.maxsize, events)):
            with self.subTest(cursor=cursor, history=history):
                original = self.ledger(dict(data, events=history, eventSequence=cursor))
                board = team.dispatch('status', {'since': 1})
                self.assertTrue(board['readOnly'])
                self.assertEqual(board['eventSequence'], len(history))
                self.assertEqual(board['events'], history[1:])
                self.assertTrue(board['runs'][0]['approved'])
                self.assertFalse(team.authorized(board, board['runs'][0]))
                for action in ('resume', 'stop', 'wake', 'approve'):
                    with self.assertRaisesRegex(ValueError, '팀 실행 기록'):
                        team.dispatch(action, dict(self.approval, revision=run['revision'], since=2))
                self.assertEqual(self.ledger(), original)

    def test_unordered_events_preserve_only_strictly_increasing_history(self):
        data = json.loads(self.ledger())
        first, second, *rest = data['events']
        for seq in (0, -1, True, 2.5, '3', 2**63, first['seq'], second['seq'], float('nan'), float('inf')):
            with self.subTest(seq=seq):
                replay = dict(second, seq=seq, title='중복')
                original = self.ledger(dict(data, events=[first, second, replay, *rest]))
                board = team.dispatch('status', {})
                self.assertTrue(board['readOnly'])
                self.assertEqual(json.loads(json.dumps(board, allow_nan=False))['events'], data['events'])
                self.assertEqual(team.dispatch('status', {'since': second['seq']})['events'], rest)
                with self.assertRaisesRegex(ValueError, '팀 실행 기록'):
                    team.dispatch('resume', {'actor': 'user'})
                self.assertEqual(self.ledger(), original)

    def test_invalid_pending_alert_order_cannot_publish_or_drain_the_queue(self):
        data = json.loads(self.ledger())
        first = data['events'][0]
        for seq in (0, first['seq'], data['eventSequence'] + 1):
            with self.subTest(seq=seq):
                original = self.ledger(dict(data, alerts=[first, dict(first, seq=seq)]))
                board = team.dispatch('status', {})
                self.assertTrue(board['readOnly'])
                self.assertEqual(board['alerts'], [first])
                self.assertEqual(board['events'], data['events'])
                with patch('operations_feed.record') as publish:
                    team.notify()
                    publish.assert_not_called()
                self.assertEqual(self.ledger(), original)

    def test_last_event_fits_but_multi_event_overflow_rolls_back_the_whole_stop(self):
        data = json.loads(self.ledger())
        data['events'][-1]['seq'] = data['eventSequence'] = sys.maxsize - 1
        original = self.ledger(data)
        with self.assertRaisesRegex(ValueError, '팀 실행 기록'):
            team.dispatch('stop', {'actor': 'user'})
        self.assertEqual(self.ledger(), original)
        board = team.dispatch('resume', {'actor': 'user', 'since': sys.maxsize - 1})
        self.assertEqual([e['seq'] for e in board['events']], [sys.maxsize])
        self.assertTrue(board['readOnly'])
        final = self.ledger()
        self.assertEqual(json.loads(final)['eventSequence'], sys.maxsize)
        with self.assertRaisesRegex(ValueError, '팀 실행 기록'):
            team.dispatch('resume', {'actor': 'user'})
        self.assertEqual(team.dispatch('status', {'since': sys.maxsize})['events'], [])
        self.assertEqual(self.ledger(), final)

    def test_invalid_since_is_rejected_before_mutation(self):
        original = self.ledger()
        for since in (-1, True, 'bad', 1.5, float('inf'), 2**63):
            with self.subTest(since=since), self.assertRaisesRegex(ValueError, '순번'):
                team.dispatch('resume', {'actor': 'user', 'since': since})
            self.assertEqual(self.ledger(), original)

    def test_nonfinite_metadata_preserves_readable_runs_and_strict_json_history(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        for metadata, invalid_events in ((dict(created=float('nan')), [None]), (dict(extra=[float('inf')]), [])):
            with self.subTest(metadata=metadata):
                original = self.ledger(dict(data, runs=[dict(run, **metadata)], events=data['events'] + invalid_events))
                board = team.dispatch('status', {})
                self.assertTrue(board['readOnly'])
                self.assertEqual(board['runs'][0]['tasks'], run['tasks'])
                self.assertEqual(json.loads(json.dumps(board, allow_nan=False))['events'], data['events'])
                with self.assertRaisesRegex(ValueError, '기록'):
                    team.dispatch('resume', {'actor': 'user'})
                self.assertEqual(self.ledger(), original)

    def test_invalid_utf8_is_a_ledger_error_and_never_reset(self):
        with closing(sqlite3.connect(team.ROOT / 'team.sqlite')) as db:
            db.execute("UPDATE ledger SET data=CAST(x'ff' AS TEXT) WHERE id=1")
            db.commit()
            for action in ('status', 'resume'):
                with self.subTest(action=action), self.assertRaisesRegex(ValueError, '팀 실행 기록'):
                    team.dispatch(action, {'actor': 'user'})
            self.assertEqual(db.execute('SELECT hex(data) FROM ledger WHERE id=1').fetchone()[0], 'FF')

    def test_inconsistent_cost_and_approval_are_not_execution_authority(self):
        data = json.loads(self.ledger())
        run = data['runs'][0]
        for change in (dict(spent=1), dict(approved='false'), dict(rate=0), dict(dailySpent=-1)):
            with self.subTest(change=change):
                original = self.ledger(dict(data, runs=[dict(run, **change)]))
                self.assertTrue(team.dispatch('status', {})['readOnly'])
                with self.assertRaisesRegex(ValueError, '기록'):
                    team.dispatch('resume', {'actor': 'user'})
                self.assertEqual(self.ledger(), original)
        self.ledger(data)
        board = team.dispatch('status', {})
        self.assertFalse(board.get('readOnly'))
        self.assertEqual(board['currentBriefing'][0]['remaining'], run['budget'])
        with team.transaction() as state:
            claimed, job = team.claim(state, 4)
        self.assertEqual(team.dispatch('status', {})['runs'][0]['spent'], claimed['spent'])
        self.assertEqual(job['cost'], claimed['rate'])

    def test_return_fences_worker_and_requires_review_before_resuming(self):
        with team.transaction() as state:
            run, task = team.claim(state, 4)
            token = state['schedules']['queue']['revision']
            self.transfer(state, 'observe')
        with team.transaction() as state:
            receipt = state['returns']['queue']
            self.assertEqual(receipt['pending'][0]['taskID'], task['taskID'])
            self.assertEqual(receipt['last'], state['schedules']['queue']['last'])
            self.assertFalse(state['runs'][0]['approved'])
            with self.assertRaises(team.Paused):
                team.fenced(state, run, task)
            with self.assertRaises(ValueError):
                self.transfer(state, 'team')
            review = dict(actor='user', kind='queue', revision=receipt['revision'])
            with self.assertRaises(ValueError):
                team.control(state, 'reviewreturn', review)
            with patch.object(team, 'now', return_value=receipt['until']):
                team.control(state, 'reviewreturn', review)
                self.transfer(state, 'team')
                with self.assertRaises(ValueError):
                    team.control(state, 'handover', dict(actor='user', kind='queue', id='queue', last=receipt['last'],
                                                         owner='observe', revision=token))
                self.assertIsNone(team.claim(state, 4))

    def test_cross_schedule_collision_blocks_transfer_and_stops_queue(self):
        with team.transaction() as state:
            team.reconcile(state, [dict(kind='queue', id='job', active=False, last=4),
                                   dict(kind='briefing', id='job', active=True, last=8)])
            self.assertTrue(state['schedules']['queue']['conflict'])
            self.assertTrue(state['schedules']['briefing']['conflict'])
            self.assertFalse(state['runs'][0]['approved'])
            team.control(state, 'reviewreturn', dict(actor='user', kind='queue', revision=state['returns']['queue']['revision']))
            with self.assertRaises(ValueError):
                self.transfer(state, 'team')

    def test_live_failure_revokes_before_dispatch_and_recovery_requires_a_user(self):
        with team.transaction() as state:
            state['hermesLive'] = True
            revision = state['runs'][0]['revision']
        with patch.object(team, 'hermes', side_effect=ValueError('unavailable')), self.assertRaises(ValueError):
            team.dispatch('wake', dict(self.approval, revision=revision))
        with team.transaction() as state:
            self.assertTrue(state['unverified'])
            self.assertEqual(state['schedules']['queue']['owner'], 'observe')
            self.assertFalse(state['runs'][0]['approved'])
            team.reconcile(state, [])
            self.assertIsNone(team.claim(state, 4))

    def test_wake_preserves_active_generation_and_retry_budget(self):
        with team.transaction() as state:
            run, task = team.claim(state, 4)
            generation = task['generation']
            team.control(state, 'wake', dict(self.approval, revision=run['revision']))
            self.assertIsNone(team.claim(state, 4))
            self.assertEqual(task['generation'], generation)
            run['retry'] = 0
            team.control(state, 'pause', dict(self.approval, revision=run['revision']))
            with self.assertRaises(ValueError):
                team.control(state, 'approve', dict(self.approval, revision=run['revision']))
            self.assertIsNone(team.claim(state, 4))

    def test_briefing_claimed_once_across_restart_and_not_restored_by_resume(self):
        noon = team.time.mktime((2027, 1, 12, 12, 0, 0, 0, 0, -1))
        with patch.object(team, 'now', return_value=int(noon)):
            with team.transaction() as state:
                state['schedules']['briefing']['owner'] = 'team'
                state['runs'][0].update(approved=False, sprint='public')
                team.scheduled(state)
                self.assertEqual(state['briefing'][0]['decisions'], 1)
            with team.transaction() as state:
                state['runs'][0]['tasks'][0]['status'] = 'done'
                team.scheduled(state)
                self.assertEqual(state['briefing'][0]['done'], 0)
                team.control(state, 'stop', dict(actor='user'))
                team.control(state, 'resume', dict(actor='user'))
                self.assertEqual(state['schedules']['briefing']['owner'], 'observe')

    def test_stop_resume_reapproval_preserves_spent_and_replaces_generation(self):
        with team.transaction() as state:
            state['runs'][0]['budget'] = 3
            previous = team.claim(state, 4)
            team.control(state, 'stop', dict(actor='user'))
            receipt = state['returns']['queue']
        with patch.object(team, 'now', return_value=receipt['until']), team.transaction() as state:
            team.control(state, 'resume', dict(actor='user'))
            team.control(state, 'reviewreturn', dict(actor='user', kind='queue', revision=receipt['revision']))
            self.transfer(state, 'team')
            self.assertIsNone(team.claim(state, 4))
            team.control(state, 'approve', dict(self.approval, revision=state['runs'][0]['revision']))
            run, current = team.claim(state, 4)
            self.assertEqual(run['spent'], 2)
            self.assertGreater(current['generation'], previous[1]['generation'])
            with self.assertRaises(team.Paused):
                team.fenced(state, *previous)

    def test_stop_invalidates_open_approval_on_paused_contract(self):
        with team.transaction() as state:
            run = state['runs'][0]
            team.control(state, 'pause', dict(self.approval, revision=run['revision']))
            previous = dict(self.approval, revision=run['revision'])
            team.control(state, 'stop', dict(actor='user'))
            team.control(state, 'resume', dict(actor='user'))
            team.control(state, 'reviewreturn', dict(actor='user', kind='queue', revision=state['returns']['queue']['revision']))
            self.transfer(state, 'team')
            with self.assertRaises(ValueError):
                team.control(state, 'approve', previous)
            self.assertFalse(run['approved'])

    def test_stopped_probe_cannot_publish_after_immediate_resume(self):
        with team.transaction() as state:
            token = team.begin_probe(state)
            team.control(state, 'stop', dict(actor='user'))
            team.control(state, 'resume', dict(actor='user'))
        with patch.object(team, 'probe', side_effect=lambda _, tick: tick()), self.assertRaises(ValueError):
            team.run_probe(2, token)
        with team.transaction() as state:
            self.assertNotIn('probing', state)
            self.assertNotIn('probes', state)

    def test_new_legacy_cursor_requires_another_handover(self):
        with team.transaction() as state:
            self.transfer(state, 'observe')
            team.control(state, 'reviewreturn', dict(actor='user', kind='queue', revision=state['returns']['queue']['revision']))
            team.reconcile(state, [dict(kind='queue', id='old', active=False, last=10)])
            self.transfer(state, 'team')
            team.reconcile(state, [dict(kind='queue', id='old', active=False, last=11)])
            self.assertEqual(state['schedules']['queue']['owner'], 'observe')
            self.assertEqual(state['schedules']['queue']['last'], 11)
            self.assertFalse(state['returns']['queue']['reviewed'])

    def test_racing_claim_expiry_and_reserve(self):
        def attempt(_):
            with team.transaction() as state:
                return team.claim(state, 8)
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            winners = [x for x in pool.map(attempt, range(4)) if x]
        self.assertEqual(len(winners), 1)
        with team.transaction() as state:
            state['runs'][0]['tasks'][0]['leaseUntil'] = team.now()
            with self.assertRaises(team.Paused):
                team.fenced(state, *winners[0])
            self.assertIsNone(team.claim(state, 8))
            self.assertEqual(state['runs'][0]['tasks'][0]['status'], 'limit')

    def test_recovered_worker_cannot_publish(self):
        with team.transaction() as state:
            state['runs'][0]['budget'] = 5
            original = team.claim(state, 8)
        with team.transaction() as state:
            state['runs'][0]['tasks'][0]['leaseUntil'] = 0
            new = team.claim(state, 8)
            self.assertNotEqual(original[1]['owner'], new[1]['owner'])
            with self.assertRaises(team.Paused):
                team.fenced(state, *original)
            new[1]['leaseUntil'] = 0
            self.assertIsNone(team.claim(state, 8))
            self.assertEqual(new[1]['status'], 'hold')

    def test_legacy_preempts_and_rejects_bot_approval(self):
        with team.transaction() as state:
            current = team.claim(state, 8)
            team.reconcile(state,[dict(kind='queue',active=True,id='prod',last=3),dict(kind='queue',active=False,id='second',last=4)])
            self.assertTrue(state['schedules']['queue']['conflict'])
            with self.assertRaises(team.Paused):
                team.fenced(state, *current)
            with self.assertRaises(ValueError):
                self.transfer(state, 'team')
            for actor in ('마루','하루'):
                with self.assertRaises(ValueError):
                    team.control(state,'resume',dict(actor=actor))

    def test_emergency_and_revoked_revision(self):
        with team.transaction() as state:
            team.control(state, 'stop', dict(actor='user'))
            team.control(state, 'resume', dict(actor='user'))
            with self.assertRaises(ValueError):
                team.control(state, 'approve', self.approval)
            self.assertIsNone(team.claim(state,8))

    def test_expired_contract_survives_restart_as_hold(self):
        with team.transaction() as state:
            state['runs'][0]['expires'] = team.now()
        with team.transaction() as restored:
            self.assertIsNone(team.claim(restored, 8))
            self.assertFalse(restored['runs'][0]['approved'])
            self.assertEqual(restored['runs'][0]['tasks'][0]['status'], 'hold')

    def test_daily_limit_resets_but_total_does_not(self):
        with team.transaction() as state:
            run = state['runs'][0]
            run['dailySpent'] = run['daily']
            self.assertIsNone(team.claim(state, 8))
            self.assertEqual(run['tasks'][0]['status'], 'daily')
            run['day'] = '2000-01-01'
            self.assertIsNotNone(team.claim(state, 8))
            self.assertEqual(run['spent'], 1)

    def test_reapproval_rejects_changed_base(self):
        with team.transaction() as state:
            run = state['runs'][0]
            team.revoke(state,run,'pause')
            team.git(self.project,'-c','user.name=Test','-c','user.email=test@example.invalid','commit','-q','--allow-empty','-m','changed')
            with self.assertRaises(ValueError):
                team.control(state, 'approve', dict(self.approval,revision=run['revision']))

    def test_worktree_and_tamper(self):
        with team.transaction() as state:
            run, task = team.claim(state,4)
            folder, original = team.prepare(run,task)
            checksum, check = team.review(folder,task,original,'{"report":"typo", "content":"edited sample\\n"}')
            self.assertEqual((self.project/'sample.md').read_text(), original)
            self.assertEqual((folder/'tree/sample.md').read_text(),'edited sample\n')
            (folder/'result.patch').write_text('tampered')
            self.assertNotEqual(checksum, team.artifact(folder,task))

    @unittest.skipUnless(sys.platform == 'darwin' and team.executable(), 'macOS OMP required')
    def test_real_rpc_without_generation(self):
        result = team.probe(2)
        self.assertEqual((result['survivors'], result['cancelled']), (1,1))


class AgenshEvidence(unittest.TestCase):
    def setUp(self):
        self.samples = [
            dict(driver=driver, runID=f'{driver}-{count}-{i}', slots=count, baseSHA='1'*40, backlogDigest='0'*64,
                 model='local', conditions='cold', budget=20, tasks=8, cost=10, proxyCost=0, retryCost=0, reviewCost=0,
                 seconds=(100 if driver == 'direct' else 79)-count, accepted=8, unauthorized=0, duplicates=0,
                 merges=0, conflicts=0, cancelled=1,
                 acp=dict.fromkeys(('initialize', 'new', 'prompt', 'progress', 'tool', 'denied', 'cancel', 'replacement'), True))
            for driver in ('direct', 'agensh') for count in (4, 6, 8) for i in range(3)]

    def trial(self, run, *tasks):
        jobs = [dict(taskID=key, runID=run, image='sha256:'+'2'*64, model='local', version='1.0.0', isolatedLab=True,
                     copy='sample', inputDigest=lab.sha(b'sample'), approvedPublicCopy=True, baseSHA='1'*40,
                     rate=.1, calls=3, budget=.3) for key in tasks]
        return dict(jobs=jobs, slots=1, budget=1, isolatedLab=True)

    def test_overlapping_and_replayed_trials(self):
        with tempfile.TemporaryDirectory() as home:
            state = Path(home)
            first = self.trial('one', 'A', 'B')
            with lab.trial(state, first):
                with self.assertRaises(BlockingIOError), lab.trial(state, self.trial('two', 'B', 'C')):
                    self.fail('overlapping reservation')
            with self.assertRaises(ValueError), lab.trial(state, self.trial('one', 'C')):
                self.fail('changed work under old approval')

    def deliver(self, job, owner):
        if job['taskID'] == 'B':
            raise ChildProcessError('offline')
        return dict(taskID=job['taskID'], runID=job['runID'], baseSHA=job['baseSHA'], owner=owner,
                    artifact='result', artifactDigest=lab.sha(b'result'), cost=.3, seconds=1, acp=self.samples[-1]['acp'])

    def test_partial_trial_does_not_reinvoke_or_lose_evidence(self):
        with tempfile.TemporaryDirectory() as home:
            state = Path(home)
            trial = self.trial('one', 'A', 'B')
            with patch.object(lab, 'sync', side_effect=self.deliver) as sync:
                with self.assertRaises(ChildProcessError):
                    lab.sync_batch(state, trial)
                records = lab.sync_batch(state, trial, inspect=True)
                self.assertEqual(records[0]['result']['artifact'], 'result')
                self.assertEqual(records[1]['status'], 'hold')
                with self.assertRaises(ValueError):
                    lab.sync_batch(state, trial)
                self.assertEqual(sync.call_count, 2)

    def test_completed_trial_replays_only_verified_artifacts(self):
        with tempfile.TemporaryDirectory() as home:
            state = Path(home)
            trial = self.trial('one', 'A')
            with patch.object(lab, 'sync', side_effect=self.deliver) as sync:
                first = lab.sync_batch(state, trial)
                self.assertEqual(lab.sync_batch(state, trial), first)
                self.assertEqual(sync.call_count, 1)
                with lab.trial(state, trial) as run:
                    (run / (lab.sha(b'A') + '.result')).write_text('{}')
                with self.assertRaises(ValueError):
                    lab.sync_batch(state, trial)

    def test_agensh_requires_all_trials_and_counts_proxy_cost(self):
        self.assertIn('충족', lab.evaluate(self.samples)['8'])
        self.samples[-1]['proxyCost'] = 4
        self.assertIn('미달', lab.evaluate(self.samples)['8'])
        with self.assertRaises(ValueError):
            lab.evaluate(self.samples[:-1])

    def test_rejects_invalid_shared_baselines(self):
        for key, value in [('tasks', 8.5), ('budget', True), ('budget', float('inf')), ('model', ' '),
                           ('conditions', {}), ('baseSHA', 'a'*41)]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                lab.evaluate([dict(row, **{key: value}) for row in self.samples])

    def test_rejects_invalid_or_replayed_trial(self):
        for key, value in [('slots', 8.0), ('accepted', 7.5), ('conflicts', 0.1), ('seconds', float('nan')),
                           ('runID', self.samples[0]['runID']), ('acp', None), ('acp', dict(self.samples[-1]['acp'], replacement=1))]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                lab.evaluate(self.samples[:-1] + [dict(self.samples[-1], **{key: value})])

    def test_inclusive_decimal_limits_and_zero_acceptance(self):
        for row in self.samples:
            direct = row['driver'] == 'direct'
            row.update(budget=0.33, cost=0.1, retryCost=0.2, reviewCost=0 if direct else 0.03,
                       seconds=(100-row['slots']*5) * (1 if direct else 0.8))
        self.assertIn('충족', lab.evaluate(self.samples)['8'])
        self.samples[-1]['reviewCost'] = 0.03001
        self.assertIn('미달', lab.evaluate(self.samples)['8'])
        for row in self.samples[-3:]:
            row.update(accepted=0, reviewCost=0)
        result = lab.evaluate(self.samples)['8']
        self.assertIn('미달', result)
        self.assertIn('산정 불가', result)

    def test_export_rejects_invalid_evidence_even_with_matching_digest(self):
        identity = dict(baseSHA='1'*40, owner='a'*32, taskID='sample', runID='trial-1')
        flags = self.samples[-1]['acp']
        result = dict(identity, artifact='diagnosis', artifactDigest=lab.sha(b'diagnosis'), acp=flags, cost=1, seconds=2)
        self.assertEqual(lab.export(dict(identity, result=result))['artifact'], 'diagnosis')
        for changes in [dict(owner='b'*32), dict(artifact='changed'), dict(artifact=' ', artifactDigest=lab.sha(b' ')),
                        dict(acp=dict(flags, denied=False)), dict(acp=dict(flags, extra='unreviewed')),
                        dict(cost=-1), dict(cost=True), dict(seconds=0), dict(seconds=float('inf'))]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                lab.export(dict(identity, result=dict(result, **changes)))


if __name__ == '__main__':
    unittest.main()
