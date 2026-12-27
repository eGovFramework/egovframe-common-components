import json
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import baseline
import environment_choices as scope
import ops_config as cfg


class EnvironmentScope(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patcher=patch.object(scope,'ROOT',Path(tmp.name).resolve()/'environment')
        patcher.start()
        self.addCleanup(patcher.stop)
        choices=patch.object(cfg,'ROOT',scope.ROOT.parent/'choices')
        choices.start()
        self.addCleanup(choices.stop)
        paths=patch.object(scope.ops_evidence,'BIN',(scope.ROOT.parent/'bin',))
        paths.start()
        self.addCleanup(paths.stop)

    def test_cached_scope_cannot_overwrite_newer_confirmation(self):
        import io
        choices=dict(scope.defaults('si'),was='external')
        with patch.object(scope.time,'time',return_value=1000):
            scope.save('si',dict(choices=choices,confirm=['was']))
        token=baseline.ops.digest(scope.load('si'))
        with patch.object(scope.time,'time',return_value=2000):
            scope.save('si',dict(choices=choices,confirm=['was']))
        request=dict(choices=scope.defaults('si'),confirm=[],scopeToken=token)
        with patch.object(baseline.w,'STATE',scope.ROOT.parent/'state'), \
             patch.object(baseline.sys,'stdin',io.TextIOWrapper(io.BytesIO(json.dumps(request).encode()))):
            with self.assertRaisesRegex(ValueError,'점검 범위가 바뀌었습니다'):
                baseline.main(['si','scope'])
        self.assertEqual(scope.load('si'),(choices,{'was':2000}))

    def test_required_features_cannot_be_skipped(self):
        for key in ('monitor','notify','backup','security'):
            for invalid in ('skip','external','not-a-product'):
                choices=dict(scope.defaults('public'),**{key:invalid})
                with self.assertRaises(ValueError):
                    scope.save('public',dict(choices=choices,confirm=[]))
        self.assertFalse(scope.ROOT.exists())

    def test_confirmation_expires_without_silent_renewal(self):
        choices=dict(scope.defaults('public'),monitor='external',notify='external')
        with patch.object(scope.time,'time',return_value=1000):
            scope.save('public',dict(choices=choices,confirm=['monitor','notify']))
        labels=baseline.ENVIRONMENTS['public']
        with patch.object(scope.time,'time',return_value=1000+scope.PERIOD):
            scope.save('public',dict(choices=choices,confirm=['notify']))
            checks,*_=scope.assess('public',['monitor','notify'],labels,None)
            self.assertEqual(checks['monitor'][0],'unknown')
            self.assertEqual(checks['notify'][0],'ready')
            self.assertIn('사용자 확인',checks['notify'][1])

    def test_invalid_confirmation_is_isolated_and_requires_explicit_renewal(self):
        choices=dict(scope.defaults('public'),monitor='external',notify='external')
        labels=baseline.ENVIRONMENTS['public']
        with patch.object(scope.time,'time',return_value=1000):
            scope.save('public',dict(choices=choices,confirm=['monitor','notify']))
            path=scope.ROOT/'public.json'
            for stamp in (10**25,10**400,-1,1001):
                with self.subTest(stamp=stamp):
                    dates=dict(monitor=stamp,notify=1000)
                    path.write_text(json.dumps(dict(choices=choices,confirmed=dates)))
                    checks,settings,revision,_=scope.assess('public',['monitor','notify'],labels,None)
                    self.assertEqual(checks['monitor'][0],'unknown')
                    self.assertIsNone(next(row['date'] for row in settings if row['id']=='monitor'))
                    self.assertEqual(checks['notify'][0],'ready')
                    self.assertEqual(revision[:2],[choices,dates])
                    with self.assertRaisesRegex(ValueError,'실제로 확인'):
                        scope.save('public',dict(choices=choices,confirm=[]))
            scope.save('public',dict(choices=choices,confirm=['monitor']))
            self.assertEqual(scope.assess('public',['monitor'],labels,None)[0]['monitor'][0],'ready')

    def test_package_presence_is_not_service_evidence(self):
        with patch('ops_config.summary',return_value=('ready','패키지 있음',{'home':['grafana']})):
            checks,*_=scope.assess('public',['monitor'],baseline.ENVIRONMENTS['public'],None)
            self.assertEqual(checks['monitor'][0],'unknown')

    def test_operations_subset_uses_only_local_evidence_without_configuration(self):
        choices=dict(scope.defaults('public'),backup='external')
        scope.save('public',dict(choices=choices,confirm=['backup']))
        ids=['monitor','notify','logs','cert']
        with patch.object(cfg.transport,'command') as remote,patch.object(scope.ops_evidence,'_local',return_value=b'loki\ncaddy\n'):
            checks,*_=scope.assess('public',ids,baseline.ENVIRONMENTS['public'],None)
        remote.assert_not_called()
        self.assertEqual(set(checks),set(ids))
        self.assertEqual(checks['monitor'][0],'unconfigured')
        self.assertIn('Loki',checks['logs'][1])
        self.assertIn('Caddy',checks['cert'][1])

    def test_saved_remote_choices_take_precedence_only_in_auto_mode(self):
        with patch.object(cfg.transport,'network_allowed',return_value=False):
            for key,tool in (('logs','alloy'),('cert','certbot')):
                cfg.execute('save',key,dict(target='brain',ids=[tool]))
        labels=baseline.ENVIRONMENTS['public']
        with patch.object(cfg.transport,'command') as remote,patch.object(scope.ops_evidence,'_local',return_value=b'loki\ncaddy\n') as local:
            checks,_,revision,_=scope.assess('public',['logs','cert'],labels,None)
            self.assertEqual(checks['logs'][0],'unknown')
            self.assertIn('alloy',checks['logs'][1])
            self.assertIn('certbot',checks['cert'][1])
            self.assertIn({'brain':['alloy']},revision)
            local.assert_not_called()
            choices=dict(scope.defaults('public'),logs='loki',cert='caddy')
            scope.save('public',dict(choices=choices,confirm=[]))
            checks,*_=scope.assess('public',['logs','cert'],labels,None)
            self.assertIn('Loki',checks['logs'][1])
            self.assertIn('Caddy',checks['cert'][1])
            remote.assert_not_called()

    def test_log_and_certificate_packages_do_not_prove_operation(self):
        with patch.object(cfg,'summary',return_value=('ready','설치됨',{'home':['tool']})):
            checks,*_=scope.assess('public',['logs','cert'],baseline.ENVIRONMENTS['public'],None)
        for key in checks:
            self.assertEqual(checks[key][0],'unknown')
            self.assertIn('별도 확인',checks[key][1])

    def test_conditional_product_and_cross_group_rejection(self):
        choices=dict(scope.defaults('si'),database='external',was='skip')
        scope.save('si',dict(choices=choices,confirm=['database']))
        checks,_,_,skipped=scope.assess('si',['was','database'],baseline.ENVIRONMENTS['si'],{})
        self.assertEqual(skipped,{'was'})
        self.assertEqual(checks['database'][0],'ready')
        with self.assertRaises(ValueError):
            scope.save('si',dict(choices=dict(choices,was='postgres'),confirm=[]))

    def test_old_brain_report_can_compare_new_workbench(self):
        before=dict(schema=1,profile='llm',revision='a'*12,checks={'environment/brain-live':dict(required=True,state='ready')})
        after=dict(before,checks={'environment/brain-workbench':dict(required=True,state='missing')})
        self.assertIn('environment/brain-workbench · 없음 → 필수 누락',baseline.delta(before,after))
