import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import baseline
import environment_choices as scope


class EnvironmentScope(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patcher=patch.object(scope,'ROOT',Path(tmp.name).resolve()/'environment')
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_cached_scope_cannot_overwrite_newer_confirmation(self):
        import io
        import json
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

    def test_package_presence_is_not_service_evidence(self):
        with patch('ops_config.summary',return_value=('ready','패키지 있음',{'home':['grafana']})):
            checks,*_=scope.assess('public',['monitor'],baseline.ENVIRONMENTS['public'],None)
            self.assertEqual(checks['monitor'][0],'unknown')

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
