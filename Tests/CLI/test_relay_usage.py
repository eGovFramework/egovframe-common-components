import json
import os
import subprocess
import unittest
from unittest.mock import patch

import relay_usage as usage


NOW = 1800000000


def limit(meter, left, seconds=3600):
    return dict(id=meter, label='private@example.com', status='ok',
                amount=dict(unit='percent', used=100-left, remaining=left, limit=100),
                window=dict(id='5h', resetsAt=(NOW+seconds)*1000))


def report(provider, limits, **metadata):
    return dict(provider=provider, limits=limits, fetchedAt=NOW*1000,
                metadata=dict(metadata, email='private@example.com', credentialId='private-id'))


@patch.dict(os.environ, {}, clear=True)
class SubscriptionUsage(unittest.TestCase):
    def test_antigravity_uses_tightest_thinking_level_and_only_live_meters(self):
        def meter(left, reset=NOW+600):
            return dict(quotaInfo=dict(remainingFraction=left, resetTime=reset))
        models = {'claude-opus-5-low': meter(.9), 'claude-opus-5-high': meter(.2),
                  'gemini-3.8-flash-tiered': meter(.8), 'gemini-4-neon': meter(1, NOW),
                  'gemini-4-argon': meter(True), 'gemini-4-carbon': meter(1.1)}
        data = dict(plan='Google AI Pro', models=models, groups={'claude-opus-5': dict(
            supportedThinkingLevels=[dict(thinkingSuffix=s) for s in ('low', 'high')])})
        selectors = ['antigravity-cli/'+key for key in ('claude-opus-5','gemini-3.8-flash',
                     'gemini-4-neon','gemini-4-argon','gemini-4-carbon')]
        def account(n=1):
            return usage._cloud('antigravity', [], ['antigravity-cli']*n, selectors, NOW, data)
        row = account()
        self.assertEqual([w['remaining'] for w in row['windows']], [20,80])
        self.assertEqual((row['ready'], row['remaining'], row['manual']), (True,80,False))
        self.assertFalse(account(2)['ready'])
        del models['claude-opus-5-low']
        models['gemini-3.8-flash-tiered'] = meter(0)
        self.assertFalse(account()['ready'])
        self.assertEqual(account()['remaining'], 0)

    def test_tightest_window_with_own_reset_and_no_identity(self):
        data = report('anthropic', [limit('anthropic:5h', 82), limit('anthropic:7d', 14, 86400)],
                      subscriptionPlan='Pro')
        data['limits'][1]['window']['id'] = '7d'
        row = usage._cloud('claude', [data], ['anthropic'], ['anthropic/claude-sonnet-5'], NOW)
        self.assertTrue(row['ready'])
        self.assertEqual((row['plan'], row['remaining'], row['reset']), ('Pro', 14, NOW+86400))
        self.assertEqual([w['label'] for w in row['windows']], ['5시간', '7일'])
        self.assertNotIn('private', json.dumps(row))

    def test_copilot_only_chat_determines_routing(self):
        chat = limit('copilot:chat', 50)
        chat['amount'] = dict(unit='credits', limit=200, remaining=199)
        chat['window'] = dict(id='monthly')
        premium = limit('copilot:premium', 0)
        premium.update(status='unknown', amount=dict(unit='credits', limit=0, remaining=0, used=0))
        data = report('github-copilot', [premium, chat, limit('copilot:completions', 3)],
                      plan='individual', quotaResetDate='2027-02-01')
        def account():
            return usage._cloud('copilot', [data], ['github-copilot'], ['github-copilot/gpt-4.1'], NOW)
        row = account()
        self.assertTrue(row['ready'])
        self.assertEqual(row['remaining'], 99.5)
        self.assertEqual(row['reset'], 1801440000)
        self.assertEqual([w['remaining'] for w in row['windows']], [0, 199, 3])
        chat['amount']['remaining'] = 0
        self.assertFalse(account()['ready'])
        data['limits'].remove(chat)
        self.assertFalse(account()['ready'])
        self.assertIsNone(account()['remaining'])
        self.assertTrue(account()['manual'])

    def test_muse_requires_both_observed_windows_and_subscription_auth(self):
        rolling, weekly = limit('300m', 81), limit('1w', 21, 86400)
        for item in (rolling, weekly):
            item['window']['id'] = item['id']
        data = report('muse-code', [rolling, weekly], tier='Power Usage')

        def account(auth='muse-code'):
            return usage._cloud('muse', [data], [auth], ['muse-code/muse-spark-1.3'], NOW)

        row = account()
        self.assertTrue(row['ready'])
        self.assertEqual((row['plan'], row['remaining'], row['reset']), ('Power Usage', 21, NOW+86400))
        self.assertEqual([w['label'] for w in row['windows']], ['300분', '1주'])
        self.assertNotIn('private', json.dumps(row))
        self.assertFalse(account('meta')['ready'])
        with patch.dict(os.environ, {'META_API_KEY': 'private'}):
            self.assertFalse(account()['ready'])
        weekly['notes'] = ['Carried from the last reported usage; later usage not visible']
        self.assertIsNone(account()['remaining'])
        self.assertEqual([w['label'] for w in account()['windows']], ['300분'])
        data['limits'].pop()
        self.assertFalse(account()['ready'])
        rolling['notes'] = ['Idle: no request has opened this window']
        self.assertEqual(account()['windows'], [])
        self.assertTrue(account()['manual'])
        self.assertFalse(account()['ready'])

    def test_manual_auth_does_not_imply_measured_quota_or_override_a_denial(self):
        provider = 'github-copilot'
        model = 'github-copilot/mai-code-2-flash'
        self.assertEqual(usage.provider_id(model), 'copilot')
        def account(reports, auth=(provider,)):
            return usage._cloud('copilot', reports, auth, [model], NOW)
        row = account([])
        self.assertTrue(row['manual'])
        self.assertFalse(row['ready'])
        self.assertIsNone(row['remaining'])
        self.assertFalse(account([], [])['manual'])
        self.assertFalse(account([], [provider,provider])['manual'])
        with patch.dict(os.environ, {'COPILOT_GITHUB_TOKEN': 'private'}):
            self.assertFalse(account([])['manual'])
        for denial in (dict(allowed=False), dict(limitReached=True), dict(spendOnly=True)):
            row = account([report(provider, [limit('copilot:chat', 50)], plan='individual', **denial)])
            self.assertFalse(row['manual'] or row['ready'])
        agy = ['antigravity-cli/gemini-4-neon']
        self.assertFalse(usage._cloud('antigravity', [], [], agy, NOW)['manual'])
        self.assertTrue(usage._cloud('antigravity', [], ['antigravity-cli'], agy, NOW)['manual'])
        self.assertFalse(usage._cloud('nvidia', [], [], [], NOW)['manual'])
        nim = usage._cloud('nvidia', [], [], ['nvidia/01-ai/yi-large'], NOW)
        self.assertTrue(nim['manual'])
        self.assertFalse(nim['ready'])

    def test_missing_unknown_or_contradictory_quota_blocks(self):
        for changes in [dict(status='unknown'), dict(amount={}),
                        dict(amount=dict(unit='percent', used=1, remaining=-1)),
                        dict(amount=dict(unit='percent', used=100, remaining=40)),
                        dict(amount=dict(unit='credits', remaining=1, limit=0)),
                        dict(amount=dict(unit='percent', used=float('nan'))),
                        dict(window=dict(resetsAt=NOW-1))]:
            other = dict(limit('openai-codex:secondary', 91), **changes)
            data = report('openai-codex', [limit('openai-codex:primary', 80), other], planType='plus')
            row = usage._cloud('codex', [data], ['openai-codex'], ['openai-codex/gpt-6'], NOW)
            self.assertFalse(row['ready'], changes)
            self.assertIsNone(row['remaining'])
            json.dumps(row, allow_nan=False)

    def test_auth_billing_and_freshness(self):
        data = report('openai-codex', [limit('openai-codex:primary', 90)], planType='prolite')
        def account(count=1, now=NOW):
            return usage._cloud('codex', [data], ['openai-codex']*count, ['openai-codex/gpt-6'], now)
        self.assertTrue(account()['ready'])
        self.assertFalse(account(0)['ready'])
        self.assertFalse(account(2)['ready'])
        self.assertFalse(account(now=NOW+1800)['ready'])
        with patch.dict(os.environ, {'OPENAI_API_KEY': 'private'}):
            self.assertFalse(account()['ready'])
        data['metadata']['allowed'] = False
        self.assertFalse(account()['ready'])
        data['metadata'].update(allowed=True, planType='private-id')
        self.assertFalse(account()['ready'])
        self.assertNotIn('private', json.dumps(account()))

    def test_offline_or_malformed_cli_never_enables_cloud(self):
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.splash_auth, 'profile', return_value=None), \
             patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, b'not JSON')):
            rows = usage.snapshot()['accounts']
        self.assertTrue({'codex', 'claude', 'copilot', 'local', 'muse', 'antigravity', 'nvidia'} <= {r['id'] for r in rows})
        self.assertFalse(any(r['ready'] for r in rows))

    def test_cloud_catalog_gates_brain_and_groups_selectors_once(self):
        selectors = {'claude': 'anthropic/claude-sonnet-5', 'codex': 'openai-codex/gpt-6',
                     'copilot': 'github-copilot/claude-haiku-5.5-1m', 'muse': 'muse-code/muse-wonder-full-1.0',
                     'antigravity': 'antigravity-cli/gemini-4-neon',
                     'nvidia': 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct'}
        models = [dict(id=selector) for selector in selectors.values()]
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.lab_inference, 'catalog', return_value=(models,'')) as catalog, \
             patch.object(usage, '_usage', return_value=[]), \
             patch.object(usage.splash_auth, 'profile', return_value=dict(ip='100.64.0.1')), \
             patch.object(usage.local_ai, 'check') as probe:
            rows = usage.snapshot()['accounts']
            catalog.assert_called_once()
            probe.assert_not_called()
        self.assertEqual({row['id']: row['models'] for row in rows if row['models']},
                         {key: [value] for key, value in selectors.items()})
        self.assertFalse(any(row['ready'] or row['remaining'] is not None for row in rows))
        self.assertEqual({row['id'] for row in rows if row['catalogOnly']}, {'nvidia'})

    def test_local_only_requires_matching_registered_auth_and_no_cloud_cli(self):
        ai = usage.local_ai
        profile = dict(ip='100.64.0.1')
        base = usage.splash_auth.base_of(profile)
        models = ['brain-uncensored']
        catalog = {'providers': {ai.provider(base): ai.entry(base, models, True)}}
        result = dict(models=models, auth=True)
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(subprocess, 'run', side_effect=AssertionError('unexpected CLI')), \
             patch.object(usage.splash_auth, 'profile', return_value=profile), \
             patch.object(ai, 'catalog', return_value=('', catalog)), \
             patch.object(ai, 'check', return_value=result):
            rows = usage.snapshot(local_only=True)['accounts']
            self.assertEqual([r['id'] for r in rows if r['ready']], ['local'])
            self.assertEqual(rows[-1]['models'], ['maru-100-64-0-1-8080/brain-uncensored'])
            result['auth'] = False
            self.assertFalse(usage.snapshot(local_only=True)['accounts'][-1]['ready'])

    def test_selector_rejects_other_providers_and_contributor(self):
        for selector in ['openai/gpt-6', 'github-copilot/copilot-search-a', 'anthropic/gpt-6',
                         'meta/muse-spark-1.3', 'muse-code/muse-wonder-1.0-contributor',
                         'antigravity-cli/gemini-4-carbon-disabled', 'nvidia/../private', 'nvidia/a//b',
                         'openai-codex/gpt-6-contributor', 'maru-private/brain-uncensored', None]:
            self.assertIsNone(usage.provider_id(selector))
