import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import package_catalog as catalog
from package_catalog import dev, w


class DevelopmentPackagesTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = root = Path(sandbox.name).resolve()
        (root/'bin').mkdir()
        (root/'bin/brew').touch()
        (root/'docs').mkdir()
        profiles = dict(personal=['git', 'herdr', 'ghostty'], si=['bruno'], public=['ghostty'])
        standards = {key: dict(required=[]) for key in profiles}
        for name, rows in [('install', profiles), ('standards', standards)]:
            (root/f'docs/maru-{name}-v1.json').write_text(json.dumps(dict(version=1, profiles=rows)))
        for ctx in (patch.multiple(w, HOME=root, STATE=root/'state', BREW=root/'bin/brew', CELLAR=root/'Cellar'),
                    patch.object(w, 'repo', return_value=root), patch.object(dev, 'APPLICATIONS', root/'Applications'),
                    patch.object(dev, 'families', return_value={'pretendard', 'meslolgsnerdfontmono'}),
                    patch.object(dev, 'probe', return_value=[]), patch.dict(os.environ, PATH=str(root/'bin'))):
            ctx.start()
            self.addCleanup(ctx.stop)

    def app(self, app):
        target = self.root/'Applications'/(app+'.app')
        (target/'Contents').mkdir(parents=True)
        (target/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='test.bundle')))
        return target

    def review(self, *keys):
        return catalog.command(['review', 'personal', *keys])['rows']

    def test_unique_development_catalog_without_polluting_server_policy(self):
        _, profiles, standards = catalog.policy('personal')
        self.assertEqual(profiles['si'], ['bruno', catalog.GCM])
        self.assertEqual(profiles['public'], ['ghostty'])
        self.assertEqual(standards['personal']['required'], [])
        self.assertEqual(len(set(profiles['personal'])), len(profiles['personal']))
        self.assertEqual(set(dev.CATEGORY)-set(profiles['personal']), set())
        self.assertEqual([sum(dev.kind(k) == kind for k in dev.CATEGORY) for kind in ('formula', 'cask', 'mas')], [2, 60, 6])
        self.assertEqual(len(dev.FONTS), 15)
        for name in ['komi-store', '999999999', 'logi-options++', '--force']:
            with self.assertRaises(ValueError):
                self.review(name)
        with self.assertRaises(ValueError):
            catalog.command(['review', 'si', 'mas'])

    def test_claude_desktop_is_not_the_cli_and_existing_fonts_are_preserved(self):
        self.app('Claude')
        inv = dev.Inventory()
        self.assertEqual(inv.describe('claude', '')['state'], 'installed')
        self.assertEqual(inv.describe('claude-code', '')['state'], 'missing')
        (self.root/'bin/claude').touch(mode=0o755)
        with patch.object(w, 'run', side_effect=AssertionError('no installation allowed')):
            for row in self.review('claude-code', 'claude', 'font-pretendard', 'font-meslo-lg-nerd-font'):
                self.assertEqual((row['source'], row['route']), ('external', 'hold'))
            self.assertEqual(inv.describe('font-pretendard-std', '')['state'], 'missing')

    def test_office_apps_without_product_receipts_are_not_retry_targets(self):
        names = ['microsoft-word', 'microsoft-excel', 'microsoft-powerpoint']
        for name in names:
            self.app(dev.APPS[name])
        with patch.object(dev, 'probe', return_value=['com.microsoft.autoupdate']), \
                patch.object(w, 'run', side_effect=AssertionError('unexpected brew call')):
            for row in self.review(*names):
                self.assertEqual((row['state'], row['route']), ('unknown', 'hold'))
                self.assertIn('영수증', row['status'])

    def test_xcode_needs_store_identity_and_a_separate_mas_approval(self):
        (self.root/'bin/xcode-select').touch(mode=0o755)
        missing = self.review('497799835')[0]
        self.assertEqual((missing['route'], missing['dependencies']), ('hold', ['mas']))
        binary = w.CELLAR/'mas/2/bin/mas'
        binary.parent.mkdir(parents=True)
        binary.touch(mode=0o755)
        (self.root/'bin/mas').symlink_to(binary)
        plan = self.review('497799835')[0]
        self.assertEqual((plan['state'], plan['route']), ('missing', 'store'))
        app = self.app('Xcode')
        self.assertEqual(self.review('497799835')[0]['state'], 'unknown')
        with patch.object(dev, 'probe', side_effect=[[str(app)], ['497799835']]):
            row = self.review('497799835')[0]
            self.assertEqual((row['state'], row['route']), ('installed', 'hold'))

    def test_store_approval_is_bound_to_reviewed_mas_version(self):
        name = '497799835'
        mas = self.root/'bin/mas'
        for version in ('2', '3'):
            binary = w.CELLAR/'mas'/version/'bin/mas'
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o755)
            mas.symlink_to(binary)
            if version == '2':
                token = self.review(name)[0]['token']
                mas.unlink()
        with patch.object(catalog, 'open_terminal') as terminal:
            with self.assertRaisesRegex(ValueError, '다시 검토'):
                catalog.command(['apply', 'personal', 'custom', name, token])
            terminal.assert_not_called()

    def test_mas_rejection_stays_pending_without_purchase_or_login(self):
        binary = w.CELLAR/'mas/2/bin/mas'
        binary.parent.mkdir(parents=True)
        binary.touch(mode=0o755)
        mas = self.root/'bin/mas'
        mas.symlink_to(binary)
        name = '1265704574'
        token = self.review(name)[0]['token']
        with patch.object(w, 'run', return_value=''), patch.object(catalog.sys.stdin, 'isatty', return_value=True), \
                patch('builtins.input', return_value='yes'), patch.object(catalog.subprocess, 'run') as run:
            run.return_value.returncode = 1
            request = catalog.command(['apply', 'personal', 'custom', name, token])['request']
            run.assert_not_called()
            with self.assertRaisesRegex(ValueError, '승인 거부'):
                catalog.command(['terminal', 'personal', 'custom', name, token+'.'+request])
            run.assert_called_once_with([mas, 'install', name], cwd=w.HOME, env=unittest.mock.ANY)
            self.assertEqual(catalog.approval(name), dict(id=request, status='held'))

    def test_partial_install_keeps_verified_formula_and_blocks_reinstall(self):
        formula = dict(formulae=[dict(name='mas', versions=dict(stable='2'), tap='homebrew/core')])
        cask = dict(casks=[dict(token='codex', version='1', tap='homebrew/cask')])
        def brew(*args, **kw):
            if args[1] == 'info':
                return json.dumps(formula if '--formula' in args else cask)
            if args[-1] == 'codex':
                raise ValueError('offline')
            self.assertEqual(args, (w.BREW, 'install', '--formula', 'mas'))
            binary = w.CELLAR/'mas/2/bin/mas'
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o755)
            (self.root/'bin/mas').symlink_to(binary)
        with patch.object(w, 'run', side_effect=brew):
            first, second = self.review('mas', 'codex')
            catalog.command(['apply', 'personal', 'custom', 'mas', first['token']])
            with self.assertRaisesRegex(ValueError, 'offline'):
                catalog.command(['apply', 'personal', 'custom', 'codex', second['token']])
            self.assertEqual([r['route'] for r in self.review('mas', 'codex')], ['hold', 'install'])
            self.assertTrue((self.root/'bin/mas').is_file())

    def test_package_receipt_and_denied_driver_approval(self):
        with patch.object(dev, 'probe', return_value=['io.macfuse.installer.components.core']):
            self.assertEqual(self.review('macfuse')[0]['route'], 'hold')
        info = dict(casks=[dict(tap='homebrew/cask', token='macfuse', version='5', depends_on={})])
        with patch.object(w, 'run', return_value=json.dumps(info)), patch.object(catalog.sys.stdin, 'isatty', return_value=True), \
                patch('builtins.input', return_value='no'), patch.object(w, 'logged_change') as change:
            step = self.review('macfuse')[0]
            self.assertEqual(step['route'], 'terminal')
            request = catalog.command(['apply', 'personal', 'custom', 'macfuse', step['token']])['request']
            args = ['terminal', 'personal', 'custom', 'macfuse', step['token']+'.'+request]
            with self.assertRaisesRegex(ValueError, '보류'):
                catalog.command(args)
            self.assertEqual(catalog.approval('macfuse')['status'], 'held')
            with self.assertRaisesRegex(ValueError, '만료'):
                catalog.command(args)
            change.assert_not_called()

    def test_failed_terminal_launch_revokes_request_before_retry(self):
        name = 'zoom'
        info = dict(casks=[dict(tap='homebrew/cask', token=name, version='1')])
        with patch.object(w, 'run', return_value=json.dumps(info)), \
                patch.object(catalog, 'open_terminal', side_effect=[OSError('launch failed'), {}]), \
                patch.object(catalog.sys.stdin, 'isatty', return_value=True), patch('builtins.input') as prompt:
            token = self.review(name)[0]['token']
            args = ['apply', 'personal', 'custom', name, token]
            with self.assertRaises(OSError):
                catalog.command(args)
            failed = catalog.approval(name)
            self.assertEqual(failed['status'], 'failed')
            with self.assertRaisesRegex(ValueError, '만료'):
                catalog.command(['terminal', 'personal', 'custom', name, token+'.'+failed['id']])
            prompt.assert_not_called()
            retry = catalog.command(args)
            self.assertNotEqual(failed['id'], retry['request'])
            self.assertEqual(catalog.approval(name), dict(id=retry['request'], status='waiting'))

    def test_dependencies_and_external_changes_invalidate_previous_approval(self):
        info = dict(casks=[dict(tap='homebrew/cask', token='codex', version='1', depends_on={'formula': ['ripgrep']})])
        with patch.object(w, 'run', side_effect=lambda *a, **kw: json.dumps(info)), patch.object(w, 'logged_change') as change:
            step = self.review('codex')[0]
            self.assertEqual(step['dependencies'], ['ripgrep'])
            args = ['apply', 'personal', 'custom', 'codex', step['token']]
            info['casks'][0]['depends_on'] = {}
            with self.assertRaises(ValueError):
                catalog.command(args)
            info['casks'][0]['depends_on'] = {'formula': ['ripgrep']}
            (self.root/'bin/codex').touch(mode=0o755)
            with self.assertRaises(ValueError):
                catalog.command(args)
            change.assert_not_called()

    def test_homebrew_success_without_the_expected_binary_is_not_success(self):
        info = dict(casks=[dict(tap='homebrew/cask', token='claude-code', version='1')])
        def brew(*args, **kw):
            if args[1] == 'info':
                return json.dumps(info)
            self.assertEqual(args, (w.BREW, 'install', '--cask', 'claude-code'))
            (self.root/'Caskroom/claude-code/1').mkdir(parents=True)
        with patch.object(w, 'run', side_effect=brew):
            step = self.review('claude-code')[0]
            with self.assertRaisesRegex(ValueError, '설치 대상'):
                catalog.command(['apply', 'personal', 'custom', 'claude-code', step['token']])
