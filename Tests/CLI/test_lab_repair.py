import json
from pathlib import Path
from tempfile import TemporaryDirectory
from lab_runner_case import LabRunnerCase
from unittest.mock import patch

import lab_repair as repair
import model_access
import studio


class RepairTests(LabRunnerCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name).resolve()/'repair.json'
        access = patch.object(model_access,'PATH',self.path.with_name('access.json'))
        access.start()
        self.addCleanup(access.stop)
        locations = patch.object(repair,'REPORT',self.path)
        locations.start()
        self.addCleanup(locations.stop)
        self.data = dict(problem='Double the input',tests=[dict(input=1,expected=2),dict(input=3,expected=6)])
        self.local = repair.inference.Model('maru-lab/brain-uncensored','fixture')
        self.one = 'function solve(x){return 2;}'
        self.both = 'function solve(x){return 2*x;}'

    def record(self):
        return json.loads(self.path.read_text())

    def run_local(self,*codes):
        with patch.object(self.local,'ask',side_effect=[(c,4,10,False) for c in codes]) as ask:
            repair.execute(self.local,self.data)
            return [call.args[0] for call in ask.call_args_list]

    def panel(self,request='',model='cloud/a',data=None):
        page = studio.Page('tokens',name=json.dumps(data or self.data))
        page.request,page.model_b = request,model
        models = [dict(id=m) for m in (self.local.name,'cloud/a','cloud/b','apple/on-device')]
        with patch.object(repair.inference,'catalog',return_value=(models,'')), \
             patch.object(repair.inference,'target',side_effect=lambda name:name), \
             patch.object(repair,'primary',return_value=self.local.name):
            repair.panel(page)
        return page

    def test_stop_on_first_success_and_keep_unfailed_tests_private(self):
        requests = self.run_local('function solve(){throw Error("fail")}','```js\n'+self.both+'\n```')
        self.assertNotIn('expected',requests[0])
        self.assertIn('fail',requests[1])
        self.assertNotIn('"expected":6',requests[1])
        self.assertEqual(self.record()['source'],self.both)
        self.assertIsNone(self.record()['failure'])
        self.assertNotIn('repair-delegate',self.panel().actions)
        self.assertEqual(self.path.stat().st_mode & 0o077,0)

    def test_limit_preview_and_delegation_restarts_all_tests(self):
        requests=self.run_local(*([self.one]*4))
        self.assertEqual(len(requests),4)
        self.assertIn('"actual":2',requests[-1])
        self.assertEqual(self.record()['failure']['index'],2)
        action='repair-delegate'
        approved=self.panel(action).execute(action)
        self.assertIn(self.one,approved['message'])
        self.assertIn('"expected":6',approved['message'])
        self.assertNotIn('"expected":2',approved['message'])
        with self.assertRaises(ValueError):
            self.panel(action,model='cloud/b').execute(action,approved['token'])
        for denied in ('','apple/on-device',self.local.name,'cloud/unknown'):
            with self.assertRaises(ValueError):
                self.panel(action,model=denied)
        with self.assertRaises(ValueError):
            self.panel(action,data=dict(self.data,problem='different'))
        with patch.object(repair.inference.Model,'ask',return_value=('function solve(){return 6}',22,94,False)):
            self.panel(action).execute(action,approved['token'])
        self.assertEqual(self.record()['failure']['index'],1)
        self.assertNotIn(action,self.panel().actions)
        self.assertEqual(self.record()['steps'][-1]['model'],'cloud/a')

    def test_policy_revocation_stops_before_resending_failed_code(self):
        def revoke(*args,**kwargs):
            model_access.PATH.write_text(json.dumps(dict(version=1,rules={
                self.local.name:dict(publicOnly=False,areas=['knowledge'])})))
            return self.one,1,2,False
        with patch.object(self.local,'ask',side_effect=revoke) as ask, self.assertRaisesRegex(ValueError,'협업 권한'):
            repair.execute(self.local,self.data)
        self.assertEqual(ask.call_count,1)
        self.assertEqual(self.record()['source'],self.one)

    def test_no_escalation_on_connection_failure(self):
        with patch.object(self.local,'ask',side_effect=[(self.one,1,2,False),ValueError('offline')]):
            with self.assertRaisesRegex(ValueError,'offline'):
                repair.execute(self.local,self.data)
        self.assertNotIn('repair-delegate',self.panel().actions)
        self.assertEqual(self.record()['source'],self.one)
        clear='repair-clear'
        approval=self.panel(clear).execute(clear)
        self.run_local(self.both)
        with self.assertRaises(ValueError):
            self.panel(clear).execute(clear,approval['token'])
        self.assertEqual(self.record()['source'],self.both)
        action=self.panel(clear)
        action.execute(clear,action.execute(clear)['token'])
        self.assertFalse(self.path.exists())

    def test_input_limits_and_json_semantics(self):
        self.assertTrue(repair.matches({'a':[1,2],'b':None},{'b':None,'a':[1.0,2]}))
        self.assertFalse(repair.matches([{'k':True}],[{'k':1}]))
        self.assertFalse(repair.matches([False],[0]))
        for tests in ([],self.data['tests']*17,[dict(input=0)], [dict(input=2**53,expected=2)],
                      [dict(input=1,expected=float('nan'))]):
            with self.assertRaises(ValueError):
                repair.parse(json.dumps(dict(self.data,tests=tests)))
        for problem in ('  ','Authorization: Bearer confidential'):
            with self.assertRaises(ValueError):
                repair.parse(json.dumps(dict(self.data,problem=problem)))
        self.assertEqual(repair.parse(json.dumps(self.data)),self.data)
