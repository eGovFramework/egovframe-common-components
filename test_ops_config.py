import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import ops_config as cfg
import ops_transport as tr


class Choices(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name).resolve()
        self.hold(patch.object(cfg,'ROOT',self.folder/'choices'))
        self.online = self.hold(patch.object(tr,'network_allowed',return_value=True))
        self.connection = self.hold(patch.object(tr.token_servers,'connection',side_effect=lambda k:['ssh',k]))
        self.inv = self.hold(patch.object(tr,'execute',side_effect=self.inspect))
        self.ready = {'grafana'}
        self.resources = dict(memory=8192,free=16384,used=[])
        self.installs = []
        self.body = dict(target='home',ids=['grafana','prometheus'])
        self.hold(patch.object(cfg,'catalog',side_effect=lambda key:dict(title=key,target='home',presets=[],tools=[
            dict(id=k,label=k,hint='안내',method=m,package=p,port=n)
            for k,(m,p,n) in cfg.worker.PACKAGES.items() if k in cfg.GROUPS[key]])))

    def hold(self,p):
        self.addCleanup(p.stop)
        return p.start()

    def inspect(self,args,ids,install=False):
        if install:
            self.installs.append((args,ids))
            self.ready.update(ids)
        return dict(self.resources,tools={k:dict(state='ready' if k in self.ready else 'missing',detail=k) for k in ids})

    def request(self,verb,**kwargs):
        return cfg.execute(verb,'monitor',dict(self.body,**kwargs))

    def test_save_reset_and_restore_isolated_targets_without_network(self):
        self.assertEqual(cfg.summary('monitor')[0],'unconfigured')
        self.request('save')
        self.request('save',target='brain',ids=['loki'])
        self.assertEqual(self.request('status')['ids'],['loki'])
        self.assertEqual(self.request('reset')['selections'],{'brain':['loki']})
        self.assertEqual(cfg.summary('monitor')[0],'unknown')
        self.assertEqual(cfg.summary('notify')[0],'unconfigured')
        self.connection.assert_not_called()
        self.inv.assert_not_called()

    def test_probe_before_selection_ignores_other_missing_tools_and_expires(self):
        self.request('probe',ids=[])
        self.assertEqual(cfg.summary('monitor')[0],'unconfigured')
        self.request('save',ids=['grafana'])
        self.assertEqual(cfg.summary('monitor')[0],'ready')
        self.request('save')
        self.assertEqual(cfg.summary('monitor')[0],'missing')
        with patch.object(cfg.time,'time',return_value=cfg.time.time()+3601):
            self.assertEqual(cfg.summary('monitor')[0],'unknown')
        self.inv.side_effect = ValueError('실패')
        with self.assertRaises(ValueError):
            self.request('probe')
        self.assertEqual(cfg.summary('monitor')[0],'unknown')

    def test_invalid_inputs_never_reach_ssh(self):
        for override in (dict(ids=['slack']),dict(ids=['grafana','grafana']),dict(target='x'),dict(ids=[';echo']),dict(ids=[])):
            with self.assertRaises(ValueError):
                self.request('plan',**override)
        self.connection.assert_not_called()

    def test_only_missing_then_verify(self):
        plan = self.request('plan')
        self.assertFalse(self.installs)
        self.resources['free'] -= 1
        result = self.request('apply',token=plan['token'])
        self.assertEqual(self.installs,[(['ssh','home'],['prometheus'])])
        self.assertTrue(result['saved'])
        self.assertEqual(cfg.summary('monitor')[0],'ready')
        with self.assertRaises(ValueError):
            self.request('apply',token=plan['token'])

    def test_approval_bound_to_target_selection_and_time(self):
        token = self.request('plan')['token']
        for override in (dict(target='brain'),dict(ids=['prometheus'])):
            with self.assertRaises(ValueError):
                self.request('apply',token=token,**override)
        with patch.object(cfg.time,'time',return_value=cfg.time.time()+601),self.assertRaises(ValueError):
            self.request('apply',token=token)
        self.request('save',ids=['grafana'])
        with self.assertRaises(ValueError):
            self.request('apply',token=token)
        self.assertFalse(self.installs)

    def test_resource_or_policy_change_blocks_installation(self):
        token = self.request('plan')['token']
        for change in (dict(memory=1024),dict(used=[9090]),dict(free=10)):
            with patch.dict(self.resources,change):
                self.assertTrue(self.request('plan')['blocked'])
                with self.assertRaises(ValueError):
                    self.request('apply',token=token)
        self.online.return_value = False
        self.assertNotIn('token',self.request('plan'))
        self.assertFalse(self.installs)

    def test_bad_ssh_payload_and_private_errors(self):
        response = self.inspect([],['grafana'])
        with self.assertRaises(ValueError):
            tr.validate(response,['grafana','prometheus'])
        with patch.object(tr.subprocess,'run') as process:
            process.return_value.returncode = 255
            process.return_value.stderr = b'private diagnostic'
            with self.assertRaises(ValueError) as raised:
                original_dispatch(['ssh','home'],['grafana'])
            self.assertNotIn('private',str(raised.exception))


original_dispatch = tr.execute
