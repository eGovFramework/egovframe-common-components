from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import relay
import relay_policy as policy


NOW = 1800000000
LOCAL = 'maru-192-0-2-1-8080/brain-uncensored'
ASTRA = 'openai-codex/gpt-6.3-astra'
MINI = 'openai-codex/gpt-5.4-mini'
SONNET = 'anthropic/claude-sonnet-5-6'
OPUS = 'anthropic/claude-opus-4-6'
LUNA = 'github-copilot/gpt-5.6-luna'


def account(provider, *models, remaining=75, reset=None, ready=True):
    return dict(id=provider, models=list(models), ready=ready, remaining=remaining, reset=reset)


class RelayPolicy(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.access = Path(tmp.name)/'access.json'
        access = patch.object(policy.model_access,'PATH',self.access)
        access.start()
        self.addCleanup(access.stop)
        self.settings = policy.defaults()
        self.settings['providers'] = ['codex', 'claude', 'copilot', 'local']
        self.codex = account('codex', MINI, ASTRA)
        self.claude = account('claude', SONNET, OPUS)
        self.copilot = account('copilot', LUNA)
        self.local = account('local', LOCAL, remaining=None)
        self.snapshot = dict(at=NOW, accounts=[self.local, self.copilot, self.claude, self.codex])

    def routes(self, role='lead', exclude=(), **changes):
        settings = policy.validate(dict(self.settings, **changes))
        return policy.select(settings, self.snapshot, role, exclude)

    def test_invalid_settings_never_expand_access(self):
        for changes in [dict(mode='api'), dict(overage=True), dict(automatic=1), dict(enabled='false'),
                        dict(concurrency=True), dict(concurrency=5), dict(reserve=4), dict(reserve=51),
                        dict(reserve=10.0), dict(providers=['codex', 'codex']), dict(providers=[{}]),
                        dict(providers=['openai']), dict(roles={'lead': 'auto'}),
                        dict(roles=dict(self.settings['roles'], review='external')),
                        dict(fees={'codex': -1}), dict(fees={'api': 0}), dict(fees={'claude': True}),
                        dict(enabled=True, mode='local', providers=['codex'])]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                policy.validate(dict(self.settings, **changes))
        with self.assertRaises(ValueError):
            self.routes('unknown')

    def test_catalog_entries_do_not_count_as_routable_providers(self):
        with self.assertRaises(ValueError):
            self.routes(enabled=True, providers=['nvidia'])
        with self.assertRaises(ValueError):
            self.routes(enabled=True, providers=['local','nvidia'], localHelp=False)
        self.assertEqual(self.routes(providers=['nvidia']), [])
        for mode, help_enabled in [('balanced', True), ('local', False)]:
            routes = self.routes(enabled=True, providers=['nvidia','local'], mode=mode, localHelp=help_enabled)
            self.assertEqual([route['model'] for route in routes], [LOCAL])
        routes = self.routes(enabled=True, providers=['nvidia','codex'], localHelp=False)
        self.assertEqual([route['model'] for route in routes], [ASTRA])

    def test_legacy_catalog_only_policy_can_be_repaired_but_not_launched(self):
        legacy = dict(self.settings, enabled=True, providers=['local', 'nvidia'], localHelp=False)
        with tempfile.TemporaryDirectory() as root, patch.object(relay, 'ROOT', Path(root).resolve()):
            path = relay.ROOT / 'settings.json'
            relay.store(path, legacy)
            with patch.object(relay, 'personal', side_effect=ValueError('권한 없음')):
                for action in ('dashboard', 'status'):
                    report = relay.main(action, {})
                    self.assertEqual(report['settings'], legacy)
                    self.assertFalse(any(report['routes'].values()))
            for action in ('save', 'plan', 'launch', 'resume'):
                with self.subTest(action=action), self.assertRaisesRegex(ValueError, '협업 가능한'):
                    relay.main(action, legacy)
            self.assertEqual(relay.read(path), legacy)
            repaired = dict(legacy, localHelp=True)
            relay.main('save', repaired)
            self.assertEqual(relay.settings(), repaired)
            relay.store(path, dict(legacy, reserve=-1))
            with self.assertRaises(ValueError):
                relay.main('dashboard', {})

    def test_preview_does_not_require_launch_consent_or_grant_cloud_access(self):
        routes = policy.select(policy.validate(policy.defaults()), self.snapshot, 'lead')
        self.assertEqual([r['model'] for r in routes], [LOCAL])
        self.assertEqual(self.routes(mode='local', localHelp=False), routes)
        self.local['ready'] = False
        self.assertEqual(self.routes(mode='local'), [])

    def test_public_only_model_cannot_displace_a_permitted_model_or_be_pinned(self):
        free = 'github-copilot/gpt-9-luna-free-auto-1m'
        self.copilot['models'].append(free)
        self.assertEqual(self.routes(providers=['copilot'])[0]['model'], LUNA)
        self.copilot['models'] = [free]
        self.assertEqual(self.routes(enabled=True,providers=['copilot']), [])
        self.assertEqual(self.routes(enabled=True,mode='manual',providers=['copilot'],
                                     automatic=False,review=False,
                                     roles=dict(lead=free,scout='off',worker='off',review='off')), [])

    def test_filtered_meter_and_manual_unknown_quota_cannot_restore_access(self):
        fast = 'antigravity-cli/gemini-3.8-flash'
        other = 'antigravity-cli/gemini-4-neon'
        row = account('antigravity',fast,other)
        row['windows'] = [dict(model=fast,remaining=99,reset=NOW+60),
                          dict(model=other,remaining=40,reset=NOW+60)]
        self.snapshot['accounts'] = [row]
        self.settings.update(enabled=True,providers=['antigravity'])
        rule = dict(publicOnly=False,areas=['knowledge'])
        relay.store(self.access,dict(version=1,rules={fast:rule}))
        self.assertEqual(self.routes(mode='economy')[0]['model'],other)
        row.update(windows=[],manual=True,ready=False,remaining=None)
        self.assertEqual(self.routes(mode='manual',automatic=False,review=False,
                                     roles=dict(lead=fast,scout='off',worker='off',review='off')), [])

    def test_context_size_and_snapshot_dates_do_not_outrank_standard_models(self):
        base='github-copilot/gpt-6-luna'
        self.copilot['models']=[LUNA,base+'-1m',base,LUNA+'-free-auto',LUNA+'-utility']
        self.assertEqual(self.routes('worker')[0]['model'],base)
        general='github-copilot/gpt-4o'
        self.copilot['models']=[general+'-2024-11-20',general]
        self.assertEqual(self.routes('worker',providers=['copilot'])[0]['model'],general)

    def test_copilot_scout_prefers_standard_chat_unless_economy_or_pinned(self):
        mini = 'github-copilot/gpt-4o-mini'
        general = 'github-copilot/gpt-4.1'
        self.copilot['models'] = [mini, LUNA, general, 'github-copilot/gpt-6-luna','github-copilot/gpt-4o']
        self.assertEqual([r['model'] for r in self.routes('scout', providers=['copilot'])],
                         [general,'github-copilot/gpt-4o'])
        self.assertEqual(self.routes('worker',providers=['copilot'])[1]['model'],general)
        self.assertEqual(self.routes('scout', providers=['copilot'],mode='economy')[0]['model'], mini)
        roles = dict(lead=LUNA,scout=mini,worker='off',review='off')
        self.assertEqual(self.routes('scout', providers=['copilot'],mode='manual',automatic=False,review=False,roles=roles)[0]['model'],mini)

    def test_role_fit_with_equal_headroom(self):
        for role, model in [('lead', ASTRA), ('worker', LUNA), ('review', OPUS), ('scout', LOCAL)]:
            with self.subTest(role=role):
                self.assertEqual(self.routes(role)[0]['model'], model)
        self.assertEqual(self.routes('scout', localHelp=False)[0]['model'], MINI)
        self.assertEqual(self.routes('worker', providers=['claude'])[0]['model'], SONNET)

    def test_economy_and_performance_choose_different_available_models(self):
        self.assertEqual(self.routes(mode='economy')[0]['model'], LOCAL)
        self.assertEqual(self.routes(mode='economy', localHelp=False)[0]['model'], MINI)
        self.assertEqual(self.routes('scout', mode='performance', providers=['codex', 'local'])[0]['model'], ASTRA)
        self.codex['models'] = [MINI]
        self.assertEqual(self.routes(mode='performance')[0]['model'], OPUS)

    def test_custom_prefers_assignment_without_bypassing_exclusions(self):
        self.settings['roles']['lead'] = 'copilot'
        self.assertEqual(self.routes(mode='custom')[0]['model'], LUNA)
        choices = self.routes(mode='custom', exclude=['copilot', 'claude'])
        self.assertEqual([r['model'] for r in choices], [ASTRA, LOCAL])
        self.copilot['remaining'] = 10
        self.assertEqual(self.routes(mode='custom')[0]['model'], ASTRA)

    def test_antigravity_never_borrows_another_models_balance(self):
        opus, flash, unknown = ['antigravity-cli/'+m for m in ('claude-opus-5','gemini-3.8-flash','gemini-4-neon')]
        row = account('antigravity', opus, flash, unknown, remaining=90)
        row['windows'] = [dict(model=opus, remaining=10, reset=NOW+600),
                          dict(model=flash, remaining=90, reset=NOW+300)]
        self.snapshot['accounts'].append(row)
        self.settings.update(enabled=True, providers=['antigravity','codex'])
        self.assertEqual(self.routes(exclude=['codex'])[0]['model'], flash)
        cfg = dict(mode='manual', automatic=False, review=False,
                   roles=dict(lead=opus,worker='off',review='off',scout='off'))
        self.assertEqual(self.routes(**cfg), [])
        cfg['roles']['lead'] = unknown
        self.assertEqual(self.routes(**cfg), [])
        row['windows'][1]['reset'] = NOW
        self.assertEqual(self.routes(exclude=['codex']), [])

    def test_new_providers_require_opt_in_and_quota_support(self):
        meta = account('meta', 'meta/muse-spark-1.3')
        self.snapshot['accounts'].extend([meta, account('antigravity', 'antigravity-cli/gemini-4-neon'),
                                          account('nvidia', 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct')])
        legacy = dict(self.settings, fees=dict(codex=100, claude=0, copilot=0, local=0))
        self.assertEqual(policy.validate(legacy), legacy)
        self.assertNotIn('meta', [route['id'] for route in policy.select(legacy, self.snapshot, 'review')])
        self.settings['roles']['review'] = 'meta'
        providers = ['meta', 'antigravity', 'nvidia', 'copilot']
        options = dict(mode='custom', providers=providers, fees={'meta': 100, 'nvidia': 50})
        self.assertEqual([r['id'] for r in self.routes('review', **options)], ['copilot'])

    def test_muse_grant_never_becomes_a_paid_meta_grant(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(relay, 'ROOT', Path(tmp)):
            legacy = dict(policy.defaults(), enabled=True, providers=['muse'], fees={'muse': 500})
            legacy['roles']['lead'] = 'muse'
            relay.store(relay.ROOT/'settings.json', legacy)
            current = relay.settings()
            self.assertFalse(current['enabled'])
            self.assertEqual(current['providers'], [])
            self.assertEqual(current['roles']['lead'], 'auto')
            self.assertEqual(current['fees'], {})

    def test_manual_remote_failure_distinguishes_discovery_rejection_and_access(self):
        roles = dict(lead=ASTRA, worker='off', scout=LOCAL, review='off')
        cfg = dict(self.settings, mode='manual', automatic=False, review=False, roles=roles)
        self.local.update(ready=False, models=[], reason='모델 API 연결 실패')
        def rejected(message):
            with self.assertRaisesRegex(ValueError, message):
                policy.require_manual(cfg, policy.routes(cfg, self.snapshot), self.snapshot)
        rejected('탐색·요약.*모델 API 연결 실패')
        self.local.update(rejected=[LOCAL], reason='원격 추론 서버 연결 확인')
        rejected('일시 제외')
        self.local.update(rejected=[], ready=True, models=[LOCAL])
        with patch.object(policy.model_access, 'checker', return_value=lambda model: model != LOCAL):
            rejected('협업 권한')
        self.codex.update(remaining=0)
        rejected('예비량')

    def test_manual_pins_roles_without_auto_selection_or_reserve_bypass(self):
        nim = 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct'
        self.snapshot['accounts'].append(dict(account('nvidia',nim,ready=False,remaining=None),manual=True))
        roles = dict(lead=MINI,worker=nim,scout='off',review=SONNET)
        options = dict(mode='manual', enabled=True, automatic=False, review=False,
                       providers=['codex','nvidia','claude'],roles=roles)
        self.assertEqual(self.routes(**options)[0]['model'], MINI)
        self.assertEqual(self.routes('worker', **options)[0]['model'], nim)
        self.assertEqual(self.routes('review', **options)[0]['model'], SONNET)
        self.assertEqual(self.routes('scout', **options), [])
        self.assertEqual(self.routes('worker', exclude=['nvidia'], **options), [])
        self.codex.update(remaining=10, manual=True)
        self.assertEqual(self.routes(**options), [])
        for changes in (dict(automatic=True), dict(review=True), dict(providers=['codex','claude']),
                        dict(roles=dict(roles,lead='off')), dict(roles=dict(roles,worker='nvidia/*'))):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.routes(**dict(options, **changes))

    def test_subscription_uses_only_upcoming_resets_when_enabled(self):
        self.codex.update(remaining=99, reset=NOW - 1)
        self.claude.update(remaining=35, reset=NOW + 3600)
        self.copilot.update(remaining=90, reset=NOW + 172800)
        route = self.routes(mode='subscription')[0]
        self.assertEqual(route['model'], OPUS)
        self.assertIn('초기화', route['reason'])
        self.assertEqual(self.routes(mode='subscription', resetPriority=False)[0]['model'], ASTRA)

    def test_balanced_adjusts_for_headroom_and_reset(self):
        self.codex['remaining'] = 15
        self.claude['remaining'] = 99
        self.assertEqual(self.routes()[0]['model'], OPUS)
        self.codex['reset'] = NOW + 1800
        self.assertEqual(self.routes()[0]['model'], ASTRA)
        self.assertEqual(self.routes(resetPriority=False)[0]['model'], OPUS)

    def test_unknown_or_reserved_quota_is_not_spendable(self):
        self.codex.update(remaining=None, reset=NOW - 1)
        self.claude.update(remaining=50, reset=NOW + 1)
        self.copilot.update(remaining=50.1)
        choices = self.routes(reserve=50, localHelp=False, mode='subscription')
        self.assertEqual([r['model'] for r in choices], [LUNA])
        self.copilot['ready'] = False
        self.assertEqual(self.routes(reserve=50, localHelp=False), [])

    def test_never_invents_or_crosses_model_selectors(self):
        self.codex['models'] = [SONNET, 'openai/gpt-5', 'openai-codex/gpt-5-contributor']
        self.claude['models'] = []
        self.local['models'] = ['other/brain-uncensored']
        self.assertEqual([r['model'] for r in self.routes()], [LUNA])
