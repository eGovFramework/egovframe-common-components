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

    def test_handoff_text_never_enters_launch_arguments(self):
        text = '주간 계획\n#?한글'
        with patch.object(a,'permission'), patch.object(subprocess,'run',return_value=subprocess.CompletedProcess([],0)) as run:
            for key,url in [('muse','https://muse.ai/'),('dots','https://chatgpt.com/dots'),('duet','https://claude.ai/duet')]:
                a.launch(key,'web',text)
                copy,opened = run.call_args_list[-2:]
                self.assertEqual(copy.kwargs['input'],text.encode())
                self.assertEqual(opened.args[0],['/usr/bin/open',url])
                self.assertNotIn('input',opened.kwargs)

    def test_restricted_or_invalid_never_changes_clipboard_or_opens(self):
        with patch.object(a,'permission',side_effect=ValueError('offline')) as permission, patch.object(subprocess,'run') as run:
            with self.assertRaises(ValueError): a.launch('dots','web','example')
            permission.side_effect = None
            for args in [('other','web','ok'),('dots','download','ok'),('muse','web','  '),('duet','web','가'*2800),('muse','web','password=12345678')]:
                with self.assertRaises(ValueError): a.launch(*args)
            run.assert_not_called()
