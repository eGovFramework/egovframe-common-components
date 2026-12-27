import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import package_catalog as catalog
from package_catalog import w, ops


class CatalogTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = root = Path(sandbox.name).resolve()
        (root/'docs').mkdir()
        (root/'bin').mkdir()
        (root/'bin/brew').touch()
        (root/'Brewfile').write_text('brew "gh"\nbrew "git-delta"\nbrew "git-lfs"\n')
        (root/'Brewfile.optional').write_text('brew "glab"\ncask "git-credential-manager"\n')
        names = ['gh', 'git-delta', 'git-lfs', 'glab']
        self.profiles = dict(personal=names, si=names, public=['gh'])
        self.save_profiles()
        standards = {key:dict(required=['gh']) for key in self.profiles}
        (root/'docs/maru-standards-v1.json').write_text(json.dumps(dict(version=1, profiles=standards)))
        for ctx in [patch.multiple(w, HOME=root, STATE=root/'state', BREW=root/'bin/brew', CELLAR=root/'Cellar',
                                   LINK=root/'.local/bin/omp'),
                    patch.object(w, 'repo', return_value=root), patch.object(catalog, 'GCM_BIN', root/'bin'/catalog.GCM),
                    patch.dict(os.environ, PATH=str(root/'bin'))]:
            ctx.start()
            self.addCleanup(ctx.stop)

    def save_profiles(self):
        (self.root/'docs/maru-install-v1.json').write_text(json.dumps(dict(version=1, profiles=self.profiles)))

    def rows(self, profile='personal', op='list'):
        return {r['id']:r for r in catalog.command([op, profile])['rows']}

    def declare_mise_and_omp(self):
        self.profiles['personal'] = self.profiles['personal'] + ['mise', 'omp']
        self.save_profiles()
        with (self.root/'Brewfile').open('a') as file:
            file.write('brew "mise"\n')
        config = self.root/'dot_config/mise/config.toml'
        config.parent.mkdir(parents=True)
        config.write_text(f'"{w.OMP}" = "latest"\n')

    def review(self, *names):
        return {row['id']:row for row in catalog.command(['review', 'personal', *names])['rows']}

    def test_corrupt_receipt_holds_only_affected_selection_and_blocks_old_approval(self):
        self.declare_mise_and_omp()
        self.profiles['si'] = self.profiles['personal']
        self.save_profiles()
        w.STATE.mkdir()
        receipt = w.receipt('mise')
        info = dict(formulae=[dict(name=name, tap='homebrew/core', versions=dict(stable='1'))
                              for name in ('mise', 'git-lfs')])
        with patch.object(w, 'run', return_value=json.dumps(info)):
            token = self.review('mise')['mise']['token']
            for content in (b'{', b'{}', b'\xff', b'[]', b'{"version":"1","file":[]}'):
                with self.subTest(content=content):
                    receipt.write_bytes(content)
                    for rows in (self.rows(), self.rows('si'), self.rows(op='selection')):
                        row = rows['mise']
                        self.assertEqual((row['state'], row['actions']), ('unknown', []))
                        self.assertIn('install', rows['git-lfs']['actions'])
                    rows = self.review('omp', 'mise', 'git-lfs')
                    self.assertEqual([rows[key]['route'] for key in ('omp', 'mise', 'git-lfs')],
                                     ['hold', 'hold', 'install'])
                    with self.assertRaisesRegex(ValueError, '다시 검토'):
                        catalog.command(['apply', 'personal', 'custom', 'mise', token])
                    self.assertEqual(receipt.read_bytes(), content)

    def test_unreadable_records_are_not_install_or_repair_targets(self):
        self.declare_mise_and_omp()
        w.STATE.mkdir()
        w.receipt('omp').write_text('{}')
        w.receipt('mise').symlink_to('missing')
        ops.cask_record(catalog.GCM).mkdir()
        ops.cask_record('figcraft').write_bytes(b'\xff')
        rows = self.rows()
        for key in ('mise', 'omp', catalog.GCM, 'figcraft'):
            self.assertEqual((rows[key]['state'], rows[key]['actions']), ('unknown', []))
        self.assertIn('install', rows['git-lfs']['actions'])

    def test_missing_homebrew_holds_mise_and_omp_in_either_order(self):
        self.declare_mise_and_omp()
        w.BREW.unlink()
        with patch.object(w, 'run', side_effect=AssertionError('unexpected brew call')):
            for names in (('mise', 'omp'), ('omp', 'mise')):
                rows = self.review(*names)
                self.assertEqual(rows['mise']['route'], 'hold')
                self.assertEqual(rows['omp']['route'], 'hold')
                self.assertIn('mise', rows['omp']['status'])

    def test_unverified_dependency_holds_transitive_dependents_only(self):
        self.declare_mise_and_omp()
        info = dict(formulae=[dict(name='mise', tap='homebrew/core', versions=dict(stable='1'), dependencies=['gh']),
                              dict(name='git-lfs', tap='homebrew/core', versions=dict(stable='2'))])
        with patch.object(w, 'run', return_value=json.dumps(info)):
            rows = self.review('omp', 'mise', 'gh', 'git-lfs')
        self.assertEqual({key:row['route'] for key,row in rows.items()},
                         {'omp':'hold', 'mise':'hold', 'gh':'hold', 'git-lfs':'install'})

    def test_omp_approval_survives_planned_mise_install(self):
        self.declare_mise_and_omp()
        info = dict(formulae=[dict(name='mise', tap='homebrew/core', versions=dict(stable='1'), dependencies=['openssl@3'])])
        with patch.object(w, 'run', return_value=json.dumps(info)):
            plan = self.review('mise', 'omp')
            self.assertEqual((plan['mise']['route'], plan['omp']['route']), ('install', 'install'))
            (self.root/'bin/mise').touch(mode=0o755)
            ready = self.review('omp', 'mise')
            self.assertEqual((ready['mise']['route'], ready['omp']['route']), ('hold', 'install'))
            self.assertEqual(plan['omp']['token'], self.review('omp')['omp']['token'])

    def delta(self):
        binary = w.CELLAR/'git-delta/1.0/bin/delta'
        binary.parent.mkdir(parents=True)
        binary.touch(mode=0o755)
        link = self.root/'bin/delta'
        link.symlink_to(binary)
        return link

    def test_existing_delta_and_unlinked_lfs_are_not_installable(self):
        self.delta()
        (self.root/'bin/git-lfs').symlink_to('missing')
        with patch.object(w, 'run', side_effect=AssertionError('unexpected network lookup')):
            rows = self.rows()
        self.assertEqual(rows['git-delta']['version'], '1.0')
        self.assertEqual(rows['git-delta']['source'], 'brew')
        self.assertEqual(rows['git-delta']['actions'], [])
        self.assertEqual(rows['git-lfs']['state'], 'unknown')
        self.assertFalse(rows['git-lfs']['actions'])
        self.assertIn('install', rows['glab']['actions'])
        self.assertTrue(rows['gh']['required'])
        self.assertNotIn(catalog.GCM, self.rows('public'))

    def test_listing_does_not_authorize_after_declaration_removed(self):
        self.assertIn('install', self.rows()['glab']['actions'])
        (self.root/'Brewfile.optional').write_text('')
        self.assertNotIn('install', self.rows()['glab']['actions'])
        with self.assertRaises(ValueError):
            catalog.command(['preview', 'personal', 'install', 'glab'])

    def test_required_external_install_is_not_overwritten(self):
        external = self.root/'other'
        external.mkdir()
        (external/'gh').touch(mode=0o755)
        with patch.dict(os.environ, PATH=str(external)):
            row = self.rows()['gh']
        self.assertEqual((row['source'], row['state']), ('external', 'installed'))
        self.assertFalse(row['actions'])

    def test_check_reports_revision_and_partial_failure(self):
        self.delta()
        data = dict(formulae=[dict(name='git-delta', versions=dict(stable='1.0'), revision=2, outdated=True)])
        with patch.object(w, 'run', side_effect=[json.dumps(data), ValueError('offline')]):
            result = catalog.command(['check', 'personal'])
        delta = next(r for r in result['rows'] if r['id'] == 'git-delta')
        self.assertTrue(delta['outdated'])
        self.assertEqual(delta['latest'], '1.0_2')
        self.assertIn('cask', result['warning'])

    def test_impact_changes_invalidate_confirmation_and_dependency_blocks_removal(self):
        link = self.delta()
        w.STATE.mkdir()
        w.receipt('git-delta').write_text(json.dumps(dict(version='1.0', file=w.fingerprint(link))))
        args = ['personal', 'remove', 'git-delta']
        with patch.object(w, 'run', return_value='') as run:
            plan = catalog.command(['preview', *args])
            self.assertIn('실행', plan['message'])
            self.profiles['si'] = ['gh']
            self.save_profiles()
            with self.assertRaisesRegex(ValueError, '상태가 바뀌'):
                catalog.command(['apply', *args, plan['token']])
            run.return_value = 'other-tool'
            with self.assertRaisesRegex(ValueError, 'other-tool'):
                catalog.command(['preview', *args])
        self.assertTrue(link.exists())

    def test_optional_app_approval_cannot_replace_an_external_install(self):
        target = self.root/'Applications/FigCraft.app'
        with patch.object(catalog, 'development_target', return_value=target):
            self.assertNotIn('figcraft', self.rows('public'))
            args = ['personal', 'install', 'figcraft']
            plan = catalog.command(['preview', *args])
            self.assertIn('brew install --cask figcraft', plan['message'])
            (target/'Contents').mkdir(parents=True)
            (target/'Contents/Info.plist').touch()
            self.assertFalse(self.rows()['figcraft']['actions'])
            with self.assertRaises(ValueError):
                catalog.command(['preview', *args])

    def test_antigravity_independent_development_casks_protect_external_installs(self):
        app = self.root/'Applications/Antigravity.app'
        cli = self.root/'bin/agy'
        with patch.object(catalog, 'development_target', side_effect=lambda name: cli if name == catalog.AGY else app):
            for name in (catalog.AGY, catalog.ANTIGRAVITY):
                self.assertNotIn(name, self.rows('si'))
                self.assertNotIn(name, self.rows('public'))
                plan = catalog.command(['preview', 'personal', 'install', name])
                self.assertIn('brew install --cask '+name, plan['message'])
            cli.touch(mode=0o755)
            self.assertEqual(self.rows()[catalog.AGY]['actions'], [])
            self.assertEqual(self.rows()[catalog.ANTIGRAVITY]['actions'], ['install'])
            (app/'Contents').mkdir(parents=True)
            (app/'Contents/Info.plist').touch()
            for name in (catalog.AGY, catalog.ANTIGRAVITY):
                (self.root/'Caskroom'/name/'1.0').mkdir(parents=True)
                row = self.rows()[name]
                self.assertEqual((row['version'],row['state'],row['actions']), ('1.0','installed',[]))

    def test_gcm_is_cask_and_new_external_install_blocks_application(self):
        args = ['si', 'install', catalog.GCM]
        plan = catalog.command(['preview', *args])
        self.assertIn('brew install --cask git-credential-manager', plan['message'])
        catalog.GCM_BIN.touch(mode=0o755)
        with patch.object(w, 'run') as run, self.assertRaises(ValueError):
            catalog.command(['apply', *args, plan['token']])
        run.assert_not_called()

    def test_install_from_one_profile_prevents_duplicate_in_another(self):
        def brew(*args, **kwargs):
            self.assertEqual(args, (w.BREW, 'install', '--formula', 'git-delta'))
            self.delta()
        args = ['personal', 'install', 'git-delta']
        token = catalog.command(['preview', *args])['token']
        with patch.object(w, 'run', side_effect=brew):
            catalog.command(['apply', *args, token])
        row = self.rows('si')['git-delta']
        self.assertEqual(row['state'], 'installed')
        self.assertEqual(row['actions'], ['update', 'remove'])
        with self.assertRaises(ValueError):
            catalog.command(['apply', *args, token])


if __name__ == '__main__':
    unittest.main()
