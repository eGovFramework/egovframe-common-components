import json
import os
from pathlib import Path
import plistlib
import shlex
import tempfile
import unittest
from unittest.mock import patch

import agent_hub as hub
import assistants
import model_access


class AgentHub(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name).resolve()
        self.project = home/"Developer/personal/가 ' $(echo data)"
        (self.project/'.git').mkdir(parents=True)
        self.binary = home/'omp'
        self.binary.write_text('#!/bin/sh\necho "omp v3.2.1"\n')
        self.binary.chmod(0o700)
        self.args = ['omp','terminal',str(self.project),'provider/test']
        self.patch(patch.multiple(hub.w, HOME=home, STATE=home/'state/packages'))
        self.patch(patch.object(model_access,'PATH',home/'access.json'))
        self.patch(patch.dict(os.environ, PATH=str(home)))
        self.patch(patch.object(hub.studio,'policy',return_value={'projects':['personal']}))
        self.patch(patch.object(hub.w,'repo',side_effect=ValueError('unconnected')))
        self.patch(patch.object(hub.lab_inference,'executable',return_value=str(self.binary)))
        self.catalog = self.patch(patch.object(hub.lab_inference,'catalog',return_value=([dict(id='provider/test',label='Test')],'')))
        self.allowed = self.patch(patch.object(hub.local_ai,'require_online'))
        self.opened = self.patch(patch.object(hub.w,'run'))

    def patch(self, obj):
        self.addCleanup(obj.stop)
        return obj.start()

    def test_inventory_omits_discovery_and_apply_requires_current_model(self):
        with patch.object(hub,'processes',return_value=set()):
            report = hub.main(['inventory'])
            self.assertEqual(report['models'],[])
            self.assertEqual(report['restriction'],'')
            self.catalog.assert_not_called()
            self.assertEqual(hub.main(['status'])['models'][0]['id'],self.args[3])
            self.allowed.side_effect = ValueError('restricted')
            self.assertEqual(hub.main(['inventory'])['restriction'],'restricted')
        self.allowed.side_effect = None
        approval = hub.main(['plan',*self.args])['token']
        self.catalog.return_value = ([], '모델 제거됨')
        with self.assertRaisesRegex(ValueError,'모델 제거됨'):
            hub.main(['apply',approval,*self.args])
        self.opened.assert_not_called()

    def test_collaboration_revocation_invalidates_project_launch(self):
        approval = hub.main(['plan',*self.args])['token']
        model_access.PATH.write_text(json.dumps(dict(version=1,rules={
            self.args[3]:dict(publicOnly=False,areas=['expert'])})))
        self.catalog.return_value = ([dict(id=self.args[3]),dict(id='provider/allowed')],'')
        catalog = hub.studio.main(['fleet','status','--catalog'])
        self.assertEqual([m['id'] for m in catalog['models']],['provider/allowed'])
        with self.assertRaisesRegex(ValueError,'협업 권한'):
            hub.main(['apply',approval,*self.args])
        self.opened.assert_not_called()

    def test_preview_then_quoted_terminal_command(self):
        preview = hub.main(['plan',*self.args])
        self.opened.assert_not_called()
        self.assertIn(str(self.project),preview['message'])
        self.assertIn('provider/test',preview['message'])
        hub.main(['apply',preview['token'],*self.args])
        command = self.opened.call_args.args[-1].read_text().splitlines()[1]
        args = shlex.split(command)
        config = args[args.index('--config')+1]
        self.assertEqual(args,['exec','/usr/bin/env','-C',str(self.project),
                         'PATH='+os.environ['PATH'],str(self.binary),'--offline','--model','provider/test',
                         '--config',config,'--approval-mode','always-ask-cached',
                         '--trusted-extension',str(hub.w.BASE/'agent_activity.ts')])
        overlay = json.loads(Path(config).read_text())
        self.assertEqual(overlay['enabledModels'],['provider/test'])
        self.assertEqual(set(overlay['modelRoles'].values()),{'provider/test'})
        self.assertFalse(overlay['retry']['modelFallback'])

    def test_herdr_previews_and_exports_local_omp_without_starting_it(self):
        herdr = hub.w.HOME/'herdr'
        herdr.touch(mode=0o700)
        local = hub.w.HOME/'.local/bin/omp'
        local.parent.mkdir(parents=True)
        local.symlink_to(self.binary)
        args = ['herdr','terminal',str(self.project)]
        preview = hub.main(['plan',*args])
        self.assertIn(str(local),preview['message'])
        with patch.object(hub.w,'focus_herdr'):
            hub.main(['apply',preview['token'],*args])
        launch = shlex.split(self.opened.call_args.args[-1].read_text().splitlines()[1])
        self.assertEqual(launch[-1],str(herdr))
        self.assertIn('PATH='+str(local.parent)+':'+str(hub.w.HOME),launch)
        self.catalog.assert_not_called()
        self.allowed.assert_not_called()

    def test_native_agents_require_current_approval_and_interactive_permissions(self):
        import session_permissions as prefs
        for name in ('copilot','agy'):
            with self.subTest(name=name):
                binary = hub.w.HOME/name
                binary.symlink_to(self.binary)
                args = [name,'terminal',str(self.project)]
                preview = hub.main(['plan',*args])
                self.assertIn('신뢰 설정',preview['message'])
                with patch.object(prefs,'effective',return_value='read'), self.assertRaises(ValueError):
                    hub.main(['apply',preview['token'],*args])
                with self.assertRaises(ValueError):
                    hub.main(['plan',*args,'extra'])
                self.opened.assert_not_called()
                hub.main(['apply',preview['token'],*args])
                command = self.opened.call_args.args[-1].read_text().splitlines()[1]
                self.assertEqual(shlex.split(command),['exec','/usr/bin/env','-C',str(self.project),
                                 'PATH='+os.environ['PATH'],str(binary),*prefs.arguments(name,'ask')])
                self.opened.reset_mock()

    def test_ide_approval_binds_verified_app_and_executable(self):
        app = hub.w.HOME/'Antigravity IDE.app'
        contents = app/'Contents'
        (contents/'MacOS').mkdir(parents=True)
        binary = contents/'MacOS/Electron'
        binary.touch(mode=0o700)
        info = contents/'Info.plist'
        args = ['antigravity-ide','app',str(self.project)]
        with patch.object(assistants,'ROOTS',(hub.w.HOME,)):
            info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier='other',CFBundleExecutable='Electron')))
            with self.assertRaises(ValueError):
                hub.main(['plan',*args])
            info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier='com.google.antigravity-ide',CFBundleExecutable='Electron')))
            preview = hub.main(['plan',*args])
            binary.write_text('changed')
            with self.assertRaises(ValueError):
                hub.main(['apply',preview['token'],*args])
            self.opened.assert_not_called()
            preview = hub.main(['plan',*args])
            hub.main(['apply',preview['token'],*args])
            self.opened.assert_called_once_with('/usr/bin/open','-a',app,self.project)

    def test_omp_approval_pins_environment_and_rejects_stale_catalog(self):
        row = dict(id=self.args[3],label='Test',environment='local')
        self.catalog.return_value = ([row],'')
        with self.assertRaisesRegex(ValueError,'환경'):
            hub.main(['plan',*self.args,'remote'])
        preview = hub.main(['plan',*self.args,'local'])
        self.assertIn('이 Mac',preview['message'])
        row['environment'] = 'unknown'
        with self.assertRaisesRegex(ValueError,'환경'):
            hub.main(['apply',preview['token'],*self.args,'local'])
        with self.assertRaises(ValueError):
            hub.main(['apply',preview['token'],*self.args])
        self.assertIn('환경 미확인',hub.main(['plan',*self.args,'unknown'])['message'])
        self.opened.assert_not_called()

    def test_registered_provider_selection_preserves_nested_model_id(self):
        models = hub.lab_inference.choices([dict(provider='nvidia',id='vendor/chat'),
                                            dict(provider='meta',id='muse-ember-1.1')])
        self.catalog.return_value = (models,'')
        for selector in ('nvidia/vendor/chat','meta/muse-ember-1.1'):
            args = [*self.args[:3],selector]
            preview = hub.main(['plan',*args])
            hub.main(['apply',preview['token'],*args])
            command = shlex.split(self.opened.call_args.args[-1].read_text().splitlines()[1])
            self.assertEqual(command[command.index('--model')+1],selector)
        with self.assertRaises(ValueError):
            hub.main(['plan',*self.args[:3],'nvidia/chat'])

    def test_predictions_require_explicit_opt_in_even_with_existing_project_permissions(self):
        import session_permissions as prefs
        self.assertIs(prefs.command(['status'])['predictions'],False)
        key = prefs.command(['set','default','develop'])['projects'][0]['id']
        self.assertIs(prefs.command(['set',key,'read'])['predictions'],False)
        self.assertIs(prefs.command(['predictions','on'])['predictions'],True)
        self.assertIs(prefs.command(['set','default','full'])['predictions'],True)
        self.assertEqual(prefs.effective(self.project),'read')
        self.assertIs(prefs.command(['predictions','off'])['predictions'],False)
        self.assertEqual(prefs.effective(self.project),'read')

    def test_changed_target_cannot_reuse_approval(self):
        approval = hub.main(['plan',*self.args])['token']
        def rejected(*args):
            with self.assertRaises(ValueError):
                hub.main(['apply',approval,*args])
        rejected('omp','ghostty',*self.args[2:])
        rejected(*self.args[:2],str(self.project.parent),self.args[3])
        rejected(*self.args[:3],'provider/unavailable')
        self.binary.write_text('updated')
        rejected(*self.args)
        approval = hub.main(['plan',*self.args])['token']
        old = self.project.rename(self.project.with_name('other'))
        self.project.symlink_to(old)
        rejected(*self.args)
        self.project.unlink()
        (self.project/'.git').mkdir(parents=True)
        rejected(*self.args)
        self.opened.assert_not_called()

    def test_managed_launch_eligibility_tracks_fork_even_for_a_connected_project(self):
        (self.project/'.git/config').write_text('[remote "origin"]\nurl = git@github.com:me/lib.git\n')
        with patch.object(hub.w,'repo',return_value=self.project), patch('essential.connected',return_value=None):
            self.assertTrue(hub.status(False)['projects'][0]['managed'])
            hub.portfolio.remember_category('github.com','me/lib','public')
            self.assertEqual(hub.status(False)['projects'],[dict(path=str(self.project),
                label='기여 · '+self.project.name,managed=False)])
            self.assertIn(str(self.project),hub.projects()[0])
    def test_restricted_profile_does_not_list_models_or_launch_ai(self):
        self.allowed.side_effect = ValueError('restricted')
        with patch.object(hub,'processes',return_value={'omp','codex-helper'}):
            report = hub.status()
        tools = {item['id']:item for item in report['tools']}
        self.assertEqual(tools['omp']['version'],'3.2.1')
        self.assertTrue(tools['omp']['running'])
        self.assertFalse(tools['codex']['running'])
        self.assertEqual(report['restriction'],'restricted')
        with self.assertRaises(ValueError):
            hub.main(['plan',*self.args])
        self.catalog.assert_not_called()
        self.opened.assert_not_called()

    def test_only_valid_assistant_app_has_version(self):
        contents = self.project/'Muse.app/Contents'
        (contents/'MacOS').mkdir(parents=True)
        (contents/'MacOS/Muse').touch(mode=0o700)
        with patch.object(assistants,'ROOTS',(self.project,)):
            for bundle in ('other','com.meta.endo'):
                (contents/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle,CFBundleShortVersionString='2.1')))
                app = next(row for row in assistants.status()['services'] if row['id']=='muse')
                self.assertEqual(app['version'],'2.1' if bundle=='com.meta.endo' else '')
                self.assertEqual(app['bundle'],bundle if bundle=='com.meta.endo' else '')
