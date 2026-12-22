import json
import plistlib
import subprocess
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import assistants as a


class Assistants(unittest.TestCase):
    def test_claude_desktop_is_not_duet(self):
        with TemporaryDirectory() as d, patch.object(a,'ROOTS',(Path(d),)):
            contents = Path(d)/'Claude Duet.app/Contents'
            (contents/'MacOS').mkdir(parents=True)
            (contents/'MacOS/Claude').touch(mode=0o755)
            for bundle,found in [('com.anthropic.claudefordesktop',False),('com.anthropic.aibo.macOS',True)]:
                (contents/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle,CFBundleExecutable='Claude')))
                self.assertEqual(bool(a.installed('duet')),found)

    def test_muse_without_executable_key_uses_only_executable_bundle_stem(self):
        with TemporaryDirectory() as d, patch.object(a,'ROOTS',(Path(d),)):
            app = Path(d)/'Muse.app'
            contents = app/'Contents'
            binary = contents/'MacOS/Muse'
            binary.parent.mkdir(parents=True)
            (binary.parent/'EndoCrashpadHandler').touch(mode=0o755)
            info = dict(CFBundleIdentifier='com.meta.endo')
            plist = contents/'Info.plist'
            plist.write_bytes(plistlib.dumps(info))
            self.assertIsNone(a.installed('muse'))
            binary.touch(mode=0o644)
            self.assertIsNone(a.installed('muse'))
            binary.chmod(0o755)
            self.assertEqual(a.installed('muse'),app)
            for change in [dict(CFBundleIdentifier='other'),dict(CFBundleExecutable='Missing'),
                           dict(CFBundleExecutable='../MacOS/Muse'),dict(CFBundleExecutable='')]:
                plist.write_bytes(plistlib.dumps({**info,**change}))
                self.assertIsNone(a.installed('muse'))

    def test_status_is_local_and_distinguishes_web_only_from_missing_apps(self):
        with patch.object(a,'ROOTS',()), patch.object(a,'permission',side_effect=ValueError('offline')), \
                patch.object(subprocess,'run') as run:
            status = json.loads(a.main(['status']))
            self.assertEqual(status['restriction'],'offline')
            services = {item['id']:item for item in status['services']}
            self.assertEqual({k:v['label'] for k,v in services.items()},{k:v['label'] for k,v in a.APPS.items()})
            self.assertIsNone(services['nim']['app'])
            self.assertIsNone(services['nim']['download'])
            self.assertIsNone(a.installed('nim'))
            for key in ('muse','antigravity','copilot'):
                self.assertTrue(services[key]['app'])
                self.assertFalse(services[key]['installed'])
            run.assert_not_called()

    def test_app_handoff_requires_matching_bundle_and_local_executable(self):
        with TemporaryDirectory() as d, patch.object(a,'ROOTS',(Path(d),)), patch.object(a,'permission'), \
                patch.object(subprocess,'run',return_value=subprocess.CompletedProcess([],0)) as run:
            for key,name,bundle in [('antigravity','Antigravity','com.google.antigravity'),
                                    ('copilot','GitHub Copilot','com.github.githubapp'),
                                    ('muse','Muse','com.meta.endo')]:
                app = Path(d)/(name+'.app')
                binary = app/'Contents/MacOS/Agent'
                binary.parent.mkdir(parents=True)
                plist = app/'Contents/Info.plist'
                plist.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle,CFBundleExecutable='Agent')))
                binary.symlink_to('/usr/bin/true')
                with self.assertRaises(ValueError): a.launch(key,'app','plan')
                run.assert_not_called()
                binary.unlink()
                binary.touch(mode=0o755)
                a.launch(key,'app','plan')
                copy,opened = run.call_args_list
                self.assertEqual(copy.kwargs['input'],b'plan')
                self.assertEqual(opened.args[0],['/usr/bin/open',str(app)])
                run.reset_mock()

    def test_ide_is_not_standalone_antigravity(self):
        with TemporaryDirectory() as d, patch.object(a,'ROOTS',(Path(d),)):
            app = Path(d)/'Antigravity IDE.app'
            binary = app/'Contents/MacOS/Electron'
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o755)
            plist = app/'Contents/Info.plist'
            for bundle in ('com.google.antigravity','com.google.antigravity-ide'):
                plist.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle,CFBundleExecutable='Electron')))
                self.assertIsNone(a.installed('antigravity'))
                found = a.app_info('antigravity-ide',include_binary=True)
                self.assertEqual(found,(app,bundle,'',binary) if bundle.endswith('-ide') else (None,'','',None))

    def test_help_and_installation_open_only_official_pages_without_copying(self):
        with patch.object(a,'permission'), patch.object(subprocess,'run',return_value=subprocess.CompletedProcess([],0)) as run:
            for key,mode,url in [('nim','docs','https://docs.nvidia.com/nim/'),
                                 ('muse','docs','https://www.meta.com/help/superintelligence/1331373868832401/'),
                                 ('antigravity','download','https://antigravity.google/download'),
                                 ('copilot','download','https://github.com/features/ai/github-app')]:
                a.main(['open',key,mode])
                run.assert_called_once_with(['/usr/bin/open',url],stderr=subprocess.DEVNULL)
                run.reset_mock()

    def test_handoff_text_never_enters_launch_arguments(self):
        text = '주간 계획\n#?한글'
        with patch.object(a,'permission'), patch.object(subprocess,'run',return_value=subprocess.CompletedProcess([],0)) as run:
            for key,url in [('muse','https://muse.ai/'),('dots','https://chatgpt.com/dots'),('duet','https://claude.ai/duet'),
                            ('antigravity','https://antigravity.google.com/'),('copilot','https://github.com/copilot'),
                            ('nim','https://build.nvidia.com/')]:
                a.launch(key,'web',text)
                copy,opened = run.call_args_list[-2:]
                self.assertEqual(copy.kwargs['input'],text.encode())
                self.assertEqual(opened.args[0],['/usr/bin/open',url])
                self.assertNotIn('input',opened.kwargs)

    def test_restricted_or_invalid_never_changes_clipboard_or_opens(self):
        with patch.object(a,'permission',side_effect=ValueError('offline')) as permission, patch.object(subprocess,'run') as run:
            with self.assertRaises(ValueError): a.launch('dots','web','example')
            permission.side_effect = None
            for args in [('other','web','ok'),('dots','download','ok'),('muse','web','  '),('duet','web','가'*2800),
                         ('muse','web','password=12345678'),('nim','app','ok'),('nim','download',None),
                         ('copilot','docs','ok'),('antigravity-ide','app',None),('antigravity','https://example.org/',None)]:
                with self.assertRaises(ValueError): a.launch(*args)
            run.assert_not_called()
