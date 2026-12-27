import json
import os
import shlex
import signal
import subprocess
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import agent_hub
import lab_inference
import portfolio
import relay
import relay_usage
from test_relay_policy import account, ASTRA, LOCAL, OPUS


class ManagedSession(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.project = str(root/"임시 '프로젝트' $(false);")
        Path(self.project).mkdir()
        self.accounts = [account('codex',ASTRA),account('claude',OPUS),account('local',LOCAL,remaining=None)]
        self.snapshot = dict(accounts=self.accounts, at=1800000000)
        self.config = dict(relay.policy.defaults(), enabled=True,providers=['codex','claude','local'])
        binaries = {}
        for key, binary in relay.TERMINALS.items():
            target = root/binary.parents[2].name/'Contents/MacOS'/binary.name
            target.parent.mkdir(parents=True)
            target.touch(mode=0o700)
            binaries[key] = target
        for obj,key,value in [(relay,'ROOT',root/"state '$(false);"),(relay,'DEFAULTS',root/'missing'),
                              (relay.model_access,'PATH',root/'access.json'),
                              (relay_usage,'attach_usage',lambda snap,local_only:None),
                              (relay.w,'STATE',root/'state/packages'),
                              (relay,'TERMINALS',binaries),(relay,'BASE',root/"앱 '$(false);"),
                              (lab_inference,'executable',lambda:'/bin/sh'),
                              (relay,'personal',lambda:None),(relay.w,'run',lambda *args:None),
                              (lab_inference,'target',lambda model:'digest:'+model),
                              (agent_hub,'projects',lambda:({self.project:'개인'},'')),
                              (portfolio,'project_group',lambda folder:'personal'),
                              (relay_usage,'snapshot',lambda **kw:self.snapshot)]:
            p = patch.object(obj,key,value)
            p.start()
            self.addCleanup(p.stop)
        relay.main('save',self.config)
        self.db = relay.Journal(relay.ROOT/'sessions.sqlite3')

    def start(self, **cfg):
        relay.main('save',dict(self.config,**cfg))
        # These routing tests exercise the unsequenced, timeline-off protocol.
        request = dict(project=self.project,terminal='terminal',timeline=False)
        token = relay.main('plan', request)['token']
        relay.main('launch', dict(request, token=token))
        self.sid = self.db.sessions()[0]['id']
        return self.send('start')['model']

    def send(self,event,model=None,**data):
        if model:
            data['provider'],data['model']=model.split('/',1)
        return relay.main('event',dict(event=event,id=self.sid,project=self.project,**data))

    def test_deep_event_input_returns_only_a_blocked_reply(self):
        result = subprocess.run([sys.executable, '-I', '-B', relay.__file__, 'event'],
                                input=b'['*1100 + b'"synthetic"' + b']'*1100, capture_output=True,
                                env={'HOME':self.project, 'PATH':'/usr/bin:/bin'})
        self.assertEqual((result.returncode, result.stderr), (0, b''))
        self.assertEqual(json.loads(result.stdout), {'blocked':'협업 요청과 기록을 확인하세요.'})

    def test_terminal_selection_is_required_available_and_approved(self):
        request = dict(project=self.project)
        with patch.object(relay.w,'run') as run:
            for invalid in (request,dict(request,terminal=''),dict(request,terminal='other')):
                with self.assertRaises(ValueError):
                    relay.main('plan',invalid)
            for terminal in ('ghostty','terminal'):
                choice = dict(request,terminal=terminal)
                token = relay.main('plan',choice)['token']
                wrong = 'terminal' if terminal=='ghostty' else 'ghostty'
                with self.assertRaises(ValueError):
                    relay.main('launch',dict(request,terminal=wrong,token=token))
                binary = relay.TERMINALS[terminal]
                binary.chmod(0o600)
                with self.assertRaises(ValueError):
                    relay.main('launch',dict(choice,token=token))
                binary.unlink()
                with self.assertRaises(ValueError):
                    relay.main('plan',choice)
                binary.touch(mode=0o700)
            run.assert_not_called()
        self.assertEqual(self.db.sessions(),[])

    def test_private_single_use_launch_and_approved_resume(self):
        for terminal in ('ghostty','terminal'):
            request = dict(project=self.project,terminal=terminal)
            with patch.object(relay.w,'run') as run:
                plan = relay.main('plan',request)
                self.assertIn(agent_hub.TERMINALS[terminal],plan['message'])
                run.assert_not_called()
                relay.main('launch',dict(request,token=plan['token']))
                sid = self.db.sessions()[0]['id']
                folder = relay.ROOT/sid
                command = folder/'MARU.command'
                app = relay.TERMINALS[terminal].parents[2]
                if terminal=='ghostty':
                    run.assert_called_once_with('/usr/bin/open','-na',app,'--args','-e','/bin/sh',command)
                else:
                    run.assert_called_once_with('/usr/bin/open','-a',app,command)
                self.assertEqual(shlex.split(command.read_text().splitlines()[1]),
                                 ['exec',str(relay.BASE/'maru'),'relay','attach',sid])
                self.assertEqual(command.stat().st_mode & 0o777,0o700)
                self.assertEqual((folder/'ticket.json').stat().st_mode & 0o777,0o600)
                resume = dict(id=sid,terminal='terminal' if terminal=='ghostty' else 'ghostty')
                with self.assertRaises(ValueError):
                    relay.main('resume-plan',resume)
                with patch.object(relay.subprocess,'call',return_value=0) as omp:
                    relay.main('attach',dict(id=sid))
                    self.assertEqual(omp.call_args.kwargs['cwd'],self.project)
                self.assertFalse(command.exists())
                self.assertFalse((folder/'ticket.json').exists())
                run.reset_mock()
                approval = relay.main('resume-plan',resume)
                self.assertIn(agent_hub.TERMINALS[resume['terminal']],approval['message'])
                for bad in (resume,dict(resume,token=plan['token']),dict(resume,terminal=terminal,token=approval['token'])):
                    with self.assertRaises(ValueError):
                        relay.main('resume',bad)
                run.assert_not_called()
                relay.main('resume',dict(resume,token=approval['token']))
                self.assertEqual(run.call_args.args[2],relay.TERMINALS[resume['terminal']].parents[2])
                self.assertEqual(self.db.get(sid)['approvals'],2)
                with self.assertRaises(ValueError):
                    relay.main('resume',dict(resume,token=approval['token']))
                with patch.object(relay.subprocess,'call',return_value=0):
                    relay.main('attach',dict(id=sid))
                relay.main('clear',dict(id=sid))

    def test_attach_rechecks_access_and_cleans_transient_session(self):
        request = dict(project=self.project,terminal='ghostty')
        relay.main('save',dict(self.config,checkpoint=False))
        with patch.object(relay.w,'run') as run:
            relay.main('launch',dict(request,token=relay.main('plan',request)['token']))
            folder = run.call_args.args[-1].parent
        with patch.object(relay,'personal',side_effect=ValueError('권한 없음')), patch.object(relay.subprocess,'call') as omp:
            with self.assertRaisesRegex(ValueError,'권한 없음'):
                relay.main('attach',dict(id=folder.name))
            omp.assert_not_called()
        self.assertFalse(folder.exists())
        with self.assertRaises(ValueError):
            self.db.get(folder.name)

    def test_edit_journal_exists_only_while_a_writable_session_runs(self):
        request = dict(project=self.project,terminal='ghostty')
        for mode in ('full','read'):
            with patch.object(relay.permissions,'effective',return_value=mode):
                plan = relay.main('plan',request)
                self.assertIn('커밋할 수 없습니다' if mode=='read' else '종료하면 지웁니다',plan['message'])
                relay.main('launch',dict(request,token=plan['token']))
                sid = self.db.sessions()[0]['id']
                path = relay.ROOT/sid/'session'

                def omp(args,**options):
                    overlay = json.loads(Path(args[args.index('--config')+1]).read_text())
                    self.assertEqual(overlay['composer'],dict(predictions=False,predictionAlternatives=False))
                    if mode=='read':
                        self.assertIn('--no-session',args)
                        self.assertFalse(path.exists())
                        return 0
                    self.assertNotIn('--no-session',args)
                    self.assertEqual(args[args.index('--session-dir')+1],str(path))
                    self.assertEqual(path.stat().st_mode & 0o777,0o700)
                    (path/'대화.jsonl').write_text('transcript')
                    # Another launch must not sweep a running session; a closed terminal must not skip cleanup.
                    relay.sweep()
                    self.assertTrue((path/'대화.jsonl').exists())
                    os.kill(os.getpid(),signal.SIGHUP)
                    return 1
                with patch.object(relay.subprocess,'call',side_effect=omp):
                    if mode=='read':
                        relay.main('attach',dict(id=sid))
                    else:
                        with self.assertRaisesRegex(ValueError,'OMP가 중단'):
                            relay.main('attach',dict(id=sid))
                self.assertFalse(path.exists())
                path.mkdir()
                (path/'대화.jsonl').write_text('left by a killed process')
                relay.main('launch',dict(request,token=relay.main('plan',request)['token']))
                self.assertFalse(path.exists())

    def test_failed_open_revokes_ticket_and_preserves_prior_checkpoint(self):
        request = dict(project=self.project,terminal='ghostty')
        with patch.object(relay.w,'run',side_effect=ValueError('open failed')):
            with self.assertRaisesRegex(ValueError,'open failed'):
                relay.main('launch',dict(request,token=relay.main('plan',request)['token']))
        self.assertEqual(self.db.sessions(),[])
        self.assertFalse(any(p.is_dir() for p in relay.ROOT.iterdir()))
        self.start()
        with patch.object(relay.subprocess,'call',return_value=0):
            relay.main('attach',dict(id=self.sid))
        request = dict(id=self.sid,terminal='ghostty')
        old = relay.main('resume-plan',request)
        self.send('memo',goal='새 기록')
        with self.assertRaises(ValueError):
            relay.main('resume',dict(request,token=old['token']))
        prior = self.db.get(self.sid)
        with patch.object(relay.w,'run',side_effect=ValueError('open failed')):
            with self.assertRaisesRegex(ValueError,'open failed'):
                relay.main('resume',dict(request,token=relay.main('resume-plan',request)['token']))
        self.assertEqual(self.db.get(self.sid),prior)
        self.assertFalse((relay.ROOT/self.sid/'ticket.json').exists())
        self.assertFalse((relay.ROOT/self.sid/'MARU.command').exists())

    def test_dashboard_shares_only_permitted_snapshots_and_purge_keeps_sessions(self):
        with patch.object(relay_usage,'snapshot',return_value=self.snapshot) as probe:
            relay.main('dashboard',{})
            relay.main('dashboard',{})
            self.assertEqual(probe.call_count,1)
            with patch.object(relay,'personal',side_effect=ValueError()):
                denied = relay.main('dashboard',{})
                self.assertFalse(any(a['ready'] for a in denied['snapshot']['accounts']))
            self.assertEqual(probe.call_count,1)
            relay.main('status',{})
            self.assertEqual(probe.call_count,2)
            os.utime(relay.ROOT/'usage.json',(1,1))
            relay.main('dashboard',{})
            self.assertEqual(probe.call_count,3)
            self.start(mode='local')
            relay.main('dashboard',{})
            self.assertEqual(probe.call_count,4)
            self.assertTrue(probe.call_args.kwargs['local_only'])
            prior = self.db.get(self.sid)
            relay.main('purge-cache',{})
            for name in ('usage.json','local.json'):
                self.assertFalse((relay.ROOT/name).exists())
            self.assertEqual(relay.settings()['mode'],'local')
            self.assertEqual(self.db.get(self.sid),prior)
            self.assertTrue((relay.ROOT/self.sid/'ticket.json').exists())
            relay.main('dashboard',{})
            self.assertEqual(probe.call_count,5)

    def test_save_rejects_fees_outside_the_app_integer_range_before_replacing_settings(self):
        settings = dict(self.config,fees={'codex':2**63-1})
        relay.main('save',settings)
        for amount in (2**63,10**100):
            with self.subTest(amount=amount), self.assertRaisesRegex(ValueError,'월 구독료'):
                relay.main('save',dict(settings,fees={'codex':amount}))
        self.assertEqual(relay.settings(),settings)

    def test_invalid_utf8_in_usage_preserves_valid_metrics_and_sessions(self):
        sid = self.db.new(self.project,'codex',ASTRA)['id']
        for model in (ASTRA,'openai-codex/gpt-5-mini'):
            self.db.record(sid,dict(event='record',model=model,input=4,estimated=0.25))
        with self.db._db(True) as db:
            db.execute("UPDATE totals SET estimated=CAST(x'ff' AS TEXT) WHERE id='codex'")
            db.execute("UPDATE models SET model=CAST(x'ff' AS TEXT) WHERE model<>?",(ASTRA,))
            db.execute("INSERT INTO history VALUES('codex',10,CAST(x'ff' AS TEXT))")
            db.execute("INSERT INTO history VALUES('codex',20,0)")
        for action in ('status','dashboard'):
            result = json.loads(json.dumps(relay.main(action,{}),allow_nan=False))
            self.assertEqual([s['id'] for s in result['sessions']],[sid])
            usage = next(m for m in result['metrics'] if m['id']=='codex')
            self.assertIsNone(usage['estimated'])
            self.assertEqual((usage['runs'],usage['input']),(2,8))
            self.assertEqual([(m['model'],m['input']) for m in usage['models']],[(ASTRA,4)])
            self.assertEqual(usage['history'],[dict(at=20,remaining=0),dict(at=self.snapshot['at'],remaining=75)])
        with self.db._db() as db:
            for table,column in [('totals','estimated'),('models','model'),('history','remaining')]:
                count = db.execute(f"SELECT count(*) FROM {table} WHERE typeof({column})='text' AND hex({column})='FF'")
                self.assertEqual(count.fetchone()[0],1,table)

    def test_dashboard_isolates_malformed_checkpoints_without_rewriting_them(self):
        good, bad_time, bad_memo, bad_text = [self.db.new(self.project,'codex',ASTRA)['id'] for _ in range(4)]
        self.db.record(good,dict(event='memo',summary='검토할 변경 사항'))
        with self.db._db(True) as db:
            db.execute('UPDATE sessions SET updated=1e999 WHERE id=?',(bad_time,))
            db.execute("UPDATE sessions SET memoSummary=x'ff' WHERE id=?",(bad_memo,))
            db.execute("UPDATE sessions SET memoSummary=CAST(x'ff' AS TEXT) WHERE id=?",(bad_text,))
        for action in ('status','dashboard'):
            result = json.loads(json.dumps(relay.main(action,{}),allow_nan=False))
            self.assertEqual([(s['id'],s['summary']) for s in result['sessions']],[(good,'검토할 변경 사항')])
        self.assertEqual(self.db.get(bad_time)['updated'],float('inf'))
        self.assertEqual(self.db.get(bad_memo)['memoSummary'],b'\xff')
        with self.db._db() as db:
            raw = db.execute('SELECT typeof(memoSummary),hex(memoSummary) FROM sessions WHERE id=?',(bad_text,))
            self.assertEqual(tuple(raw.fetchone()),('text','FF'))

    def test_cached_models_do_not_override_live_access_or_stale_launch_approval(self):
        relay.main('save',dict(self.config,providers=['codex']))
        request = dict(project=self.project,terminal='terminal')
        plan = relay.main('plan',request)
        relay.store(relay.model_access.PATH,dict(version=1,rules={
            ASTRA:dict(publicOnly=False,areas=['knowledge','expert'])}))
        report = relay.main('dashboard',{})
        row = next(a for a in report['snapshot']['accounts'] if a['id']=='codex')
        self.assertEqual(row['models'],[ASTRA])
        self.assertEqual(row['collaborationModels'],[])
        self.assertFalse(any(report['routes'].values()))
        with self.assertRaises(ValueError):
            relay.main('launch',dict(request,token=plan['token']))
        self.assertEqual(self.db.sessions(),[])

    def test_revoked_child_and_corrupt_policy_stop_inflight_dispatch(self):
        self.start()
        agent = 'a'*64
        child = self.send('subagent',role='scout',agent=agent)['model']
        relay.store(relay.model_access.PATH,dict(version=1,rules={
            child:dict(publicOnly=True,areas=['public'])}))
        with self.assertRaisesRegex(ValueError,'협업 권한'):
            self.send('check',child,role='scout',agent=agent)
        self.assertNotIn(child,self.send('turn')['allowed'])
        relay.model_access.PATH.write_text('{')
        self.assertIn('blocked',self.send('start'))
        with self.assertRaises(ValueError):
            self.send('check',ASTRA)
        with patch.object(relay.subprocess,'call') as run, self.assertRaises(ValueError):
            relay.main('attach',dict(id=self.sid))
        run.assert_not_called()

    def test_limit_to_another_subscription_then_qwen_and_recovery(self):
        self.assertEqual(self.start(),ASTRA)
        self.send('memo',goal='경계값 검증 후 테스트')
        self.assertEqual(self.send('failure',ASTRA,kind='limit')['model'],OPUS)
        self.assertEqual(self.send('failure',OPUS,kind='network')['model'],LOCAL)
        self.assertTrue(self.send('check',LOCAL)['ok'])
        self.send('record',LOCAL,done=True,input=92,output=8)
        self.send('finish',state='completed')
        self.assertIn('경계값 검증',self.db.context(self.sid))
        totals = {m['id']:m for m in self.db.metrics()}
        self.assertEqual(totals['codex']['recovered'],1)
        self.assertEqual(totals['local']['models'][0]['input'],92)
        self.assertEqual(self.db.get(self.sid)['approvals'],1)
        relay.main('clear',dict(id=self.sid))
        self.assertEqual(self.db.sessions(),[])

    def test_unsequenced_memos_still_edit_and_clear_without_changing_counters(self):
        self.start()
        self.send('memo',goal='처음')
        self.send('memo',goal='나중',approved=True,blocked=True,summary='저장하지 않음')
        saved = self.db.get(self.sid)
        self.assertEqual((saved['memoGoal'],saved['memoSummary']),('나중',''))
        self.assertEqual((saved['approvals'],saved['blocked']),(1,0))
        self.send('memo',goal='')
        self.assertNotIn('나중',self.db.context(self.sid))
        with self.assertRaises(ValueError):
            self.send('memo',goal='다른 실행',sequence=1)

    def test_timeline_off_cannot_charge_again_after_shutdown(self):
        model = self.start()
        self.send('record',model,input=5)
        self.send('finish',state='completed')
        with self.assertRaises(ValueError):
            self.send('record',model,input=7)
        with self.assertRaises(ValueError):
            self.send('start')
        self.assertEqual(self.db.get(self.sid)['state'],'completed')
        self.assertEqual(next(m for m in self.db.metrics() if m['id']=='codex')['input'],5)

    def test_reserve_on_next_turn_and_role_scope(self):
        self.start()
        self.assertEqual(self.send('subagent',role='scout',agent='a'*64)['model'],LOCAL)
        self.assertEqual(self.db.get(self.sid)['model'],ASTRA)
        self.accounts[0]['remaining']=10
        relay.main('status',{})
        self.assertEqual(self.send('turn')['model'],OPUS)
        with self.assertRaises(ValueError):
            self.send('check',ASTRA)
        with self.assertRaises(ValueError):
            self.send('check','anthropic/claude-contributor')

    def test_rejected_model_cools_down_and_only_failed_child_can_advance(self):
        self.start()
        agent='a'*64
        spawn=self.send('subagent',role='worker',agent=agent)
        first,second,third=spawn['priority']
        one=dict(agent='b'*64,role='worker')
        two=dict(agent='c'*64,role='worker')
        for child in (one,two):
            self.send('check',first,definition=agent,**child)
        self.send('rejected',first,**one)
        self.assertTrue(self.send('check',second,fallbackFrom=first,**one)['ok'])
        self.assertTrue(self.send('check',first,**two)['ok'])
        self.assertTrue(self.send('check',third,fallbackFrom=second,**one)['ok'])
        with self.assertRaises(ValueError):
            self.send('check',second,fallbackFrom=third,**one)
        with self.assertRaises(ValueError):
            self.send('check',first,fallbackFrom=second,**one)
        with self.assertRaises(ValueError):
            self.send('check',second,**two)
        dashboard=relay.main('status',{})
        self.assertNotIn(first,[row['model'] for row in dashboard['routes']['worker']])
        self.assertEqual([m for a in dashboard['snapshot']['accounts'] for m in a.get('rejected',[])],[first])
        self.assertEqual(self.send('subagent',role='worker',agent='d'*64)['model'],second)
        with patch.object(relay.time,'time',return_value=relay.time.time()+1801):
            self.assertIn(first,[row['model'] for row in relay.main('status',{})['routes']['worker']])

    def test_temporary_backoff_expires_without_reviving_a_rejected_model(self):
        self.start()
        child=dict(agent='a'*64,role='worker')
        first=self.send('subagent',**child)['model']
        self.send('rejected',first,kind='network',**child)
        self.assertNotIn(first,self.send('subagent',role='worker',agent='b'*64)['priority'])
        with patch.object(relay.time,'time',return_value=relay.time.time()+61):
            self.assertIn(first,self.send('subagent',role='worker',agent='c'*64)['priority'])
        self.send('rejected',first,**child)
        self.send('rejected',first,kind='limit',**child)
        with patch.object(relay.time,'time',return_value=relay.time.time()+301):
            self.assertNotIn(first,self.send('subagent',role='worker',agent='d'*64)['priority'])

    def test_child_cannot_switch_when_disabled_or_when_reserve_is_spent(self):
        for automatic in (False,True):
            self.start(automatic=automatic)
            child=dict(agent='a'*64,role='worker')
            choice=self.send('subagent',**child)
            if automatic:
                for a in self.accounts:
                    a['ready']=False
                relay.main('status',{})
            with self.assertRaises(ValueError):
                self.send('check',choice['priority'][1],fallbackFrom=choice['model'],**child)

    def test_copilot_unsupported_selector_skips_context_alias_and_respects_consent(self):
        primary = 'github-copilot/gpt-6-luna'
        alternate = 'github-copilot/gpt-5.6-luna'
        self.accounts.append(account('copilot',primary,primary+'-1m',alternate))
        self.assertEqual(self.start(providers=['copilot']),primary)
        self.send('rejected',primary)
        self.assertEqual(self.send('failure',primary,kind='limit')['model'],alternate)
        with patch.object(relay.time,'time',return_value=relay.time.time()+3600):
            self.assertEqual([r['model'] for r in relay.main('status',{})['routes']['lead']],[alternate])
        with patch.object(relay.time,'time',return_value=relay.time.time()+86401):
            self.assertEqual(relay.main('status',{})['routes']['lead'][0]['model'],primary)

    def test_antigravity_limit_switches_families_and_recomputes_maximum(self):
        models = ['antigravity-cli/'+m for m in ('claude-opus-5','claude-sonnet-5','gemini-4-neon')]
        meters = [dict(model=m, remaining=r, reset=self.snapshot['at']+600)
                  for m,r in zip(models,[95,95,60])]
        self.accounts.append(dict(account('antigravity',*models),windows=meters))
        first = self.start(providers=['antigravity'])
        self.assertIn(first,models[:2])
        self.send('rejected',first,kind='limit')
        self.assertEqual(self.send('failure',first,kind='limit')['model'],models[2])
        account_after = relay.main('status',{})['snapshot']['accounts'][-1]
        self.assertEqual((account_after['remaining'],account_after['models']),(60,models[2:]))
        self.assertEqual(account_after['windows'],meters[2:])

    def test_acp_throttle_distinguishes_native_backoff_from_unrelated_errors(self):
        model = 'antigravity-cli/gemini-4-neon'
        meter = dict(model=model,remaining=90,reset=self.snapshot['at']+600)
        self.accounts.append(dict(account('antigravity',model),windows=[meter]))
        self.start(providers=['antigravity'])
        folder = relay.ROOT/self.sid
        logs = folder/'runtime-native'
        logs.mkdir()
        scope = folder/'scope.json'
        relay.store(scope, dict(relay.read(scope),acp=logs.name))
        since = relay.time.time()-1
        def diagnostic(at):
            return relay.time.strftime('I%m%d %H:%M:%S',relay.time.localtime(at))+'.100000 42 machine_generate.go:599] Run: attempt 1 failed (transport error (ResourceExhausted, HTTP 429): private)'
        file = logs/'acp-42.log'
        file.write_text(diagnostic(since-30)+'\nquoted HTTP 429')
        self.assertFalse(relay._acp_throttled(logs,since))
        file.write_text(diagnostic(since))
        self.assertTrue(self.send('rejected',model,kind='network',since=since)['acpThrottled'])
        row = relay.available(self.snapshot)['accounts'][-1]
        self.assertIn('ACP',row['reason'])
        self.assertNotIn('private',str(row))
        self.assertFalse(row['ready'])

    def test_acp_throttle_prefers_independent_approved_transport_only_during_cooldown(self):
        models = ['antigravity-cli/gemini-4-carbon','antigravity-cli/gemini-4-neon']
        meters = [dict(model=m,remaining=90,reset=self.snapshot['at']+900) for m in models]
        self.accounts.append(dict(account('antigravity',*models),windows=meters))
        cfg = dict(self.config, providers=['codex','antigravity'])
        until = relay.time.time()+600
        relay.store(relay.ROOT/'rejected-models.json',{'acp429:'+models[0]:until})
        snap = relay.available(self.snapshot)
        self.assertEqual([r['model'] for r in relay.policy.select(cfg,snap,'scout')],[ASTRA])
        self.assertEqual([r['model'] for r in relay.policy.select(cfg,snap,'scout',scope=models)],[models[1]])
        with patch.object(relay.time,'time',return_value=until+1):
            routes = relay.policy.routes(cfg,relay.available(self.snapshot))
            self.assertIn('antigravity',[r['id'] for r in routes['scout']])

    def test_stalled_antigravity_does_not_recapture_next_batch_or_block_siblings(self):
        models = ['antigravity-cli/gemini-4-carbon','antigravity-cli/gemini-4-neon']
        meters = [dict(model=m, remaining=80, reset=self.snapshot['at']+3600) for m in models]
        self.accounts.append(dict(account('antigravity',*models),windows=meters))
        first = self.start(providers=['antigravity'])
        self.send('rejected',first,kind='network')
        now = relay.time.time()
        with patch.object(relay.time,'time',return_value=now+120):
            remaining = relay.available(self.snapshot)['accounts'][-1]
            self.assertEqual(remaining['models'], [m for m in models if m != first])
            self.assertTrue(remaining['ready'])
        with patch.object(relay.time,'time',return_value=now+601):
            self.assertEqual(relay.available(self.snapshot)['accounts'][-1]['models'], models)

    def test_antigravity_handoff_rechecks_the_approved_models_reserve(self):
        model = 'antigravity-cli/gemini-3.8-flash'
        meter = dict(model=model, remaining=60, reset=self.snapshot['at']+600)
        self.accounts.append(dict(account('antigravity',model),windows=[meter]))
        self.assertEqual(self.start(providers=['codex','antigravity']),ASTRA)
        self.assertEqual(self.send('failure',ASTRA,kind='limit')['model'],model)
        meter['remaining'] = self.config['reserve']
        relay.main('status',{})
        self.assertIn('blocked',self.send('turn'))

    def test_manual_approval_child_binding_and_native_nested_model_accounting(self):
        nim = 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct'
        agy = 'antigravity-cli/gemini-4-neon'
        self.accounts.append(dict(account('nvidia',nim,remaining=None,ready=False),manual=True))
        self.accounts.append(dict(account('antigravity',agy),windows=[
            dict(model=agy,remaining=75,reset=self.snapshot['at']+600)]))
        cfg = dict(self.config, mode='manual', automatic=False, review=False,
                   providers=['codex','antigravity','nvidia'], roles=dict(lead=ASTRA,worker=nim,review=agy,scout='off'))
        relay.main('save',cfg)
        relay.permissions.command(['predictions','on'])
        request = dict(project=self.project,terminal='terminal',timeline=False)
        plan = relay.main('plan',request)
        self.assertIn('과금',plan['message'])
        self.assertIn('잔여량 미확인',plan['message'])
        self.assertIn(nim,plan['message'])
        self.assertIn(agy,plan['message'])
        relay.main('launch',dict(request,token=plan['token']))
        self.sid = self.db.sessions()[0]['id']
        self.assertFalse(relay.read(relay.ROOT/self.sid/'scope.json')['predictions'])
        self.assertFalse(self.send('start')['automatic'])
        agent = 'b'*64
        self.assertIn('blocked',self.send('subagent',role='scout',agent=agent))
        self.assertEqual(self.send('subagent',role='worker',agent=agent)['model'],nim)
        self.assertEqual(self.send('check',nim,role='worker',agent=agent)['role'],'worker')
        for model in (ASTRA,agy):
            with self.assertRaises(ValueError):
                self.send('check',model,role='worker',agent=agent)
        self.send('record',nim,role='worker',done=True,input=2)
        metrics = {m['id']:m for m in self.db.metrics()}
        self.assertEqual(metrics['nvidia']['models'][0]['model'],nim)
        self.assertIn('blocked',self.send('failure',ASTRA,kind='limit'))
        self.assertEqual(self.db.get(self.sid)['model'],ASTRA)

    def test_stale_failure_cannot_redirect_a_new_lead(self):
        self.start()
        self.assertEqual(self.send('failure',ASTRA,kind='network')['model'],OPUS)
        with self.assertRaises(ValueError):
            self.send('failure',ASTRA,kind='limit')
        self.assertEqual(self.db.get(self.sid)['model'],OPUS)

    def test_pending_external_change_and_disabled_switch_stop(self):
        self.start()
        self.send('tool',name='bash',phase='before',unsafe=True)
        self.assertIn('blocked',self.send('failure',ASTRA,kind='limit'))
        self.assertEqual(self.db.get(self.sid)['model'],ASTRA)
        self.assertTrue(self.db.get(self.sid)['unsafe'])
        self.start(automatic=False)
        self.assertIn('blocked',self.send('failure',ASTRA,kind='limit'))

    def test_default_no_prediction_and_stale_plan_after_opt_in(self):
        request = dict(project=self.project,terminal='terminal')
        plan = relay.main('plan',request)
        self.assertNotIn('대화 전체',plan['message'])
        relay.permissions.command(['predictions','on'])
        with self.assertRaises(ValueError):
            relay.main('launch',dict(request,token=plan['token']))
        self.assertIn('대화 전체',relay.main('plan',request)['message'])
        self.assertEqual(self.db.sessions(),[])

    def test_remote_auth_lost_after_approval_stops_attach_before_omp(self):
        self.start(mode='manual', automatic=False, review=False, providers=['codex','local'],
                   roles=dict(lead=ASTRA, scout=LOCAL, worker='off', review='off'))
        self.accounts[-1].update(ready=False, models=[], reason='원격 서버 인증 실패')
        with patch.object(relay.subprocess,'call') as run, self.assertRaisesRegex(ValueError,'원격 서버 인증 실패'):
            relay.main('attach',dict(id=self.sid))
        run.assert_not_called()

    def test_prediction_consent_must_match_the_launch_plan(self):
        relay.permissions.command(['predictions','on'])
        self.start()
        relay.permissions.command(['predictions','off'])
        with patch.object(relay.subprocess,'call') as run, self.assertRaises(ValueError):
            relay.main('attach',dict(id=self.sid))
        run.assert_not_called()

    def test_local_mode_never_probes_cloud_or_resets(self):
        relay.permissions.command(['predictions','on'])
        with patch.object(relay_usage,'snapshot',return_value=self.snapshot) as probe:
            self.assertEqual(self.start(mode='local'),LOCAL)
            self.assertIn('blocked',self.send('failure',LOCAL,kind='limit'))
            self.assertTrue(all(call.kwargs['local_only'] for call in probe.call_args_list))
        def invoke(args,cwd,env):
            overlay=json.loads(Path(args[args.index('--config')+1]).read_text())
            self.assertIn('--offline',args)
            self.assertEqual(set(overlay['modelRoles'].values()),{LOCAL})
            self.assertEqual(overlay['composer'],dict(predictions=True,predictionAlternatives=True))
            self.assertEqual(overlay['codexResets']['autoRedeemWeekly'],'no')
            self.assertFalse(overlay['retry']['modelFallback'])
            self.assertNotIn('ANTHROPIC_API_KEY',env)
            with self.assertRaises(ValueError):
                relay.main('clear',dict(id=self.sid))
            return 0
        with patch.object(relay.subprocess,'call',invoke):
            relay.main('attach',dict(id=self.sid))
        self.assertEqual(self.db.get(self.sid)['state'],'interrupted')
        with self.assertRaises(ValueError):
            relay.main('attach',dict(id=self.sid))

    def test_no_reuse_after_scope_change_or_folder_replacement(self):
        self.start()
        with patch.object(relay.subprocess,'call',return_value=0):
            relay.main('attach',dict(id=self.sid))
        relay.main('save',dict(self.config,providers=['local']))
        with self.assertRaises(ValueError):
            self.send('check',ASTRA)
        with self.assertRaises(ValueError):
            relay.main('resume-plan',dict(id=self.sid,terminal='terminal'))
        relay.main('save',self.config)
        Path(self.project).rename(self.project+'.old')
        Path(self.project).mkdir()
        with self.assertRaises(ValueError):
            self.send('turn')

    def test_untrusted_profile_and_no_consent(self):
        with patch.object(relay,'personal',side_effect=ValueError()), patch.object(relay_usage,'snapshot') as query:
            self.assertFalse(any(a['ready'] for a in relay.main('status',{})['snapshot']['accounts']))
            query.assert_not_called()
        with patch.object(portfolio,'project_group',return_value='public'), self.assertRaises(ValueError):
            self.start()
        with self.assertRaises(ValueError):
            relay.main('launch',dict(project=self.project,terminal='terminal',token=None))
        self.assertFalse(self.db.sessions())
