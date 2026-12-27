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
        self.blocked = set()
        self.hold(patch.object(cfg.w,'BASE',Path(__file__).resolve().parents[2]/'Resources/Policies'))
        self.hold(patch.object(cfg.w,'repo',return_value=self.folder))

    def hold(self,p):
        self.addCleanup(p.stop)
        return p.start()

    def inspect(self,args,ids,install=False):
        if install:
            self.installs.append((args,ids))
            self.ready.update(ids)
        return dict(self.resources,tools={k:dict(state='blocked' if k in self.blocked else 'ready' if k in self.ready else 'missing',
                                                detail=k) for k in ids})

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

    def test_blocked_selection_is_not_reported_as_already_installed(self):
        self.blocked.add('prometheus')
        plan = self.request('plan')
        self.assertTrue(plan['blocked'])
        self.assertNotIn('token',plan)
        self.assertIn('설치 차단',plan['preview'])
        self.assertNotIn('새로 설치할 패키지가 없습니다',plan['preview'])
        self.blocked.clear()
        self.ready.add('prometheus')
        plan = self.request('plan')
        self.assertFalse(plan['blocked'])
        self.assertIn('새로 설치할 패키지가 없습니다',plan['preview'])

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

    def test_bundled_choices_cannot_be_injected_through_v1(self):
        path = self.folder/'docs'/cfg.CATALOG
        path.parent.mkdir()
        policy = json.loads((cfg.w.BASE/cfg.CATALOG).read_text())
        policy['cert'] = dict(tools=[dict(id='caddy',package='another-package')])
        path.write_text(json.dumps(policy))
        with self.assertRaises(ValueError):
            self.request('status')
        result = cfg.execute('plan','cert',dict(target='mac',ids=['caddy']))
        self.assertIn('caddy',result['preview'])
        self.assertNotIn('another-package',result['preview'])
        with self.assertRaises(ValueError):
            cfg.execute('plan','logs',dict(target='home',ids=['caddy']))
        self.connection.assert_not_called()

    def test_small_target_offers_feasible_choices_only_after_probe(self):
        self.resources.update(memory=4096,free=1024)
        for group in ('monitor','notify','logs','cert'):
            with self.subTest(group=group):
                result = cfg.execute('status',group,None)
                for item in result['presets']:
                    self.assertEqual(item['fit'],'unchecked')
                    self.assertIn('GiB',item['requirements'])
                    self.assertTrue(item['reason'])
                data = cfg.execute('probe',group,dict(target='brain',ids=[]))
                selected = [item for item in data['presets'] if item['fit']=='recommended']
                self.assertTrue(selected)
                self.assertTrue(any(item['fit']=='limited' for item in data['presets']))
                for item in selected:
                    self.assertFalse(cfg.execute('plan',group,dict(target='brain',ids=item['ids']))['blocked'])
        self.assertFalse(self.installs)

    def test_role_capacity_and_availability_change_recommendations(self):
        self.ready.clear()
        self.resources.update(memory=16384,free=32768)
        def pick(group,target):
            data = cfg.execute('probe',group,dict(target=target,ids=[]))
            return [set(p['ids']) for p in data['presets'] if p['fit']=='recommended']
        self.assertEqual(pick('logs','home'),[{'alloy','loki','grafana'}])
        self.assertEqual(pick('logs','brain'),[{'alloy'}])
        self.assertNotEqual(pick('monitor','home'),pick('monitor','brain'))
        self.assertNotEqual(pick('notify','mac'),pick('notify','brain'))
        self.resources['used'] = [3000]
        self.assertEqual(pick('logs','home'),[{'alloy','loki'}])
        self.resources['free'] = 8192
        self.assertEqual(pick('logs','home'),[{'loki'}])
        self.resources['memory'] = 4096
        self.assertEqual(pick('logs','home'),[{'alloy'}])
        self.blocked.add('alloy')
        self.assertEqual(pick('logs','home'),[{'vector'}])
        self.online.return_value = False
        self.assertEqual(pick('logs','home'),[])
        self.ready.add('vector')
        self.assertEqual(pick('logs','home'),[{'vector'}])
        self.assertFalse(self.installs)

    def test_new_retention_space_warning_requires_an_updated_preview(self):
        body = dict(target='home',ids=['loki','alloy'])
        token = cfg.execute('plan','logs',body)['token']
        self.resources['free'] = 4096
        with self.assertRaises(ValueError):
            cfg.execute('apply','logs',dict(body,token=token))
        self.assertFalse(self.installs)
        plan = cfg.execute('plan','logs',body)
        self.assertFalse(plan['blocked'])
        self.assertIn('권장 사양 미달',plan['preview'])

    def test_monitoring_approval_cannot_install_shared_packages_for_logs(self):
        token = self.request('plan',ids=['loki'])['token']
        with self.assertRaises(ValueError):
            cfg.execute('apply','logs',dict(target='home',ids=['loki'],token=token))
        self.assertFalse(self.installs)
        self.assertEqual(cfg.summary('logs')[0],'unconfigured')

    def test_log_and_certificate_approvals_are_separate_and_apply_missing_only(self):
        for group,ids,missing in (('logs',['grafana','alloy','loki'],['alloy','loki']),('cert',['certbot'],['certbot'])):
            body = dict(target='home',ids=ids)
            plan = cfg.execute('plan',group,body)
            self.assertFalse(plan['saved'])
            cfg.execute('apply',group,dict(body,token=plan['token']))
            self.assertEqual(self.installs[-1],(['ssh','home'],missing))
            self.assertEqual(set(cfg.execute('status',group,None)['ids']),set(ids))
        cfg.execute('reset','logs',dict(target='home',ids=[]))
        self.assertEqual(cfg.summary('logs')[0],'unconfigured')
        self.assertEqual(cfg.summary('cert')[2],{'home':['certbot']})

    def test_caddy_secondary_ports_are_filtered_and_rechecked_before_install(self):
        body = dict(target='home',ids=['caddy'])
        token = cfg.execute('plan','cert',body)['token']
        for port in (80,443,2019):
            self.resources['used'] = [port,9090]
            report = tr.validate(self.inspect([],['caddy']),['caddy'])
            self.assertEqual(report['used'],[port])
            result = cfg.execute('probe','cert',body)
            choice = next(p for p in result['presets'] if p['ids']==['caddy'])
            self.assertEqual(choice['fit'],'limited')
            self.assertIn(str(port),choice['reason'])
            self.assertTrue(any(p['fit']=='recommended' and 'caddy' not in p['ids'] for p in result['presets']))
            self.assertNotIn('token',cfg.execute('plan','cert',body))
            with self.assertRaises(ValueError):
                cfg.execute('apply','cert',dict(body,token=token))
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
