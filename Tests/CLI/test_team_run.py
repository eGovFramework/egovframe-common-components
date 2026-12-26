import concurrent.futures
from pathlib import Path
import sys
import tempfile
import unittest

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
            team.control(s,'handover',dict(actor='user',kind='queue',id='queue',last=0,owner='team',stopped=True))
            run = team.register(s, dict(project=str(self.project),model='local',slots=4,concurrent=2,budget=2,reserve=1,rate=1,
                                        start=team.now(),expires=team.now()+600,retry=1,mode='auto',alerts=False,
                                        tasks=[dict(kind='docs',path='sample.md')]))
            self.approval = dict(actor='user',revision=run['revision'],baseSHA=run['baseSHA'],runID=run['runID'])
            team.control(s, 'approve', self.approval)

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
                team.control(state, 'handover',dict(actor='user',kind='queue',id='prod',last=3,owner='team',stopped=True))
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

    def test_agensh_requires_all_trials_and_counts_proxy_cost(self):
        samples = [dict(driver=driver, runID=driver+str(count)+str(i), slots=count, baseSHA='1'*40, backlogDigest='0'*64,
                        model='local', conditions='cold', budget=20, tasks=8, cost=10, proxyCost=0, retryCost=0, reviewCost=0,
                        seconds=(100 if driver=='direct' else 79)-count,accepted=8,unauthorized=0,duplicates=0,merges=0,conflicts=0,cancelled=1,
                        acp=dict.fromkeys(('initialize','new','prompt','progress','tool','denied','cancel','replacement'), True))
                   for driver in ('direct','agensh') for count in (4,6,8) for i in range(3)]
        self.assertIn('충족', lab.evaluate(samples)['8'])
        samples[-1]['proxyCost'] = 4
        self.assertIn('미달', lab.evaluate(samples)['8'])
        with self.assertRaises(ValueError):
            lab.evaluate(samples[:-1])

    @unittest.skipUnless(sys.platform == 'darwin' and team.executable(), 'macOS OMP required')
    def test_real_rpc_without_generation(self):
        result = team.probe(2)
        self.assertEqual((result['survivors'], result['cancelled']), (1,1))


if __name__ == '__main__':
    unittest.main()
