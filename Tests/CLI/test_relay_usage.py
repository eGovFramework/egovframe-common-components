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
        self.assertEqual([r['id'] for r in rows], ['codex', 'claude', 'copilot', 'local'])
        self.assertFalse(any(r['ready'] for r in rows))

    def test_cloud_catalog_gates_brain_and_groups_selectors_once(self):
        models = [dict(id='anthropic/claude-sonnet-5'), dict(id='openai-codex/gpt-6')]
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.lab_inference, 'catalog', return_value=(models,'')) as catalog, \
             patch.object(usage, '_usage', return_value=[]), \
             patch.object(usage.splash_auth, 'profile', return_value=dict(ip='100.64.0.1')), \
             patch.object(usage.local_ai, 'check') as probe:
            rows = usage.snapshot()['accounts']
            catalog.assert_called_once()
            probe.assert_not_called()
        self.assertEqual([row['models'] for row in rows], [['openai-codex/gpt-6'], ['anthropic/claude-sonnet-5'], [], []])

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
                         'openai-codex/gpt-6-contributor', 'maru-private/brain-uncensored', None]:
            self.assertIsNone(usage.provider_id(selector))
