import json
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
        self.project = str(root/'임시 프로젝트')
        Path(self.project).mkdir()
        self.accounts = [account('codex',ASTRA),account('claude',OPUS),account('local',LOCAL,remaining=None)]
        self.snapshot = dict(accounts=self.accounts, at=1800000000)
        self.config = dict(relay.policy.defaults(), enabled=True,providers=['codex','claude','local'])
        for obj,key,value in [(relay,'ROOT',root/'state'),(relay,'DEFAULTS',root/'missing'),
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
        request = dict(project=self.project)
        token = relay.main('plan', request)['token']
        relay.main('launch', dict(request, token=token))
        self.sid = self.db.sessions()[0]['id']
        return self.send('start')['model']

    def send(self,event,model=None,**data):
        if model:
            data['provider'],data['model']=model.split('/',1)
        return relay.main('event',dict(event=event,id=self.sid,project=self.project,**data))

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

    def test_reserve_on_next_turn_and_role_scope(self):
        self.start()
        self.assertEqual(self.send('subagent',role='scout')['model'],LOCAL)
        self.assertEqual(self.db.get(self.sid)['model'],ASTRA)
        self.accounts[0]['remaining']=10
        relay.main('status',{})
        self.assertEqual(self.send('turn')['model'],OPUS)
        with self.assertRaises(ValueError):
            self.send('check',ASTRA)
        with self.assertRaises(ValueError):
            self.send('check','anthropic/claude-contributor')

    def test_pending_external_change_and_disabled_switch_stop(self):
        self.start()
        self.send('tool',name='bash',phase='before',unsafe=True)
        self.assertIn('blocked',self.send('failure',ASTRA,kind='limit'))
        self.assertEqual(self.db.get(self.sid)['model'],ASTRA)
        self.assertTrue(self.db.get(self.sid)['unsafe'])
        self.start(automatic=False)
        self.assertIn('blocked',self.send('failure',ASTRA,kind='limit'))

    def test_local_mode_never_probes_cloud_or_resets(self):
        with patch.object(relay_usage,'snapshot',return_value=self.snapshot) as probe:
            self.assertEqual(self.start(mode='local'),LOCAL)
            self.assertIn('blocked',self.send('failure',LOCAL,kind='limit'))
            self.assertTrue(all(call.kwargs['local_only'] for call in probe.call_args_list))
        def invoke(args,cwd,env):
            overlay=json.loads(Path(args[args.index('--config')+1]).read_text())
            self.assertIn('--offline',args)
            self.assertEqual(set(overlay['modelRoles'].values()),{LOCAL})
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
        relay.main('save',dict(self.config,providers=['local']))
        with self.assertRaises(ValueError):
            self.send('check',ASTRA)
        with self.assertRaises(ValueError):
            relay.main('resume',dict(id=self.sid))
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
            relay.main('launch',dict(project=self.project,token=None))
        self.assertFalse(self.db.sessions())
