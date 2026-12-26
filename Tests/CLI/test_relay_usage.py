from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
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
    def test_antigravity_uses_both_live_limits_per_family(self):
        models = ['gemini-4-neon', 'claude-opus-5', 'gpt-oss-120b']
        selectors = ['antigravity-cli/'+model for model in models + ['gemini-3.8-flash']]
        buckets = {key: dict(remaining_fraction=fraction, reset_time=reset) for key, fraction, reset in (
            ('gemini-5h', .8, NOW+600), ('gemini-weekly', .3, NOW+86400),
            ('3p-5h', .2, NOW+900), ('3p-weekly', 1, NOW+86400))}
        data = dict(plan='Google AI Pro', models=models, buckets=buckets)

        def account(n=1):
            return usage._cloud('antigravity', [], ['antigravity-cli']*n, selectors, NOW, data)

        row = account()
        self.assertEqual(row['models'], selectors[:3])
        self.assertEqual([(w['remaining'], w['reset'], w['expires']) for w in row['windows']],
                         [(30, NOW+86400, NOW+600), (20, NOW+900, NOW+900), (20, NOW+900, NOW+900)])
        self.assertEqual((row['ready'], row['remaining'], row['manual']), (True,30,False))
        self.assertFalse(account(2)['ready'])
        del buckets['3p-weekly']['reset_time']
        self.assertEqual([w['model'] for w in account()['windows']], selectors[:1])
        buckets['gemini-5h']['remaining_fraction'] = 0
        self.assertFalse(account()['ready'])
        self.assertEqual(account()['remaining'], 0)
        for invalid in (True, None, 1.1, -1):
            buckets['gemini-5h']['remaining_fraction'] = invalid
            self.assertEqual(account()['windows'], [])
        buckets['gemini-5h'].update(remaining_fraction=1, reset_time=NOW)
        self.assertEqual(account()['windows'], [])
        del buckets['gemini-5h']
        self.assertFalse(account()['manual'])

    def test_antigravity_native_catalog_scoped_to_exact_login(self):
        identity = 'google:private@example.com'
        digest = sha256(identity.encode()).hexdigest()
        login = dict(provider='antigravity-cli', identityKey=identity, email='private@example.com')
        selectors = ['antigravity-cli/'+model for model in ('gemini-4-neon', 'claude-opus-5', 'gemini-3.8-flash')]
        models = [dict(id=model) for model in selectors]
        buckets = [dict(id='gemini-5h', remaining_fraction=.75, reset_time='2027-02-01T00:00:00Z'),
                   dict(id='gemini-weekly', remaining_fraction=.25, reset_time='2027-02-03T00:00:00Z'),
                   dict(id='3p-5h', remaining_fraction=1), dict(id='3p-weekly', remaining_fraction=1)]
        result = dict(status='SUCCESS', command=dict(data=dict(groups=[dict(buckets=buckets)])))

        def omp(args, **kwargs):
            return subprocess.CompletedProcess(args, 0, json.dumps(dict(accounts=[login], reports=[])))

        def command(args, **kwargs):
            self.assertEqual(kwargs['stderr'], subprocess.DEVNULL)
            if args[0] == 'omp':
                return b'private-grant'
            self.assertEqual(args[0], binary)
            env = kwargs['env']
            self.assertEqual((Path(env['HOME'])/'.gemini').resolve(), account.resolve())
            self.assertNotIn('GOOGLE_API_KEY', env)
            self.assertEqual(env['AGY_CLI_FORCE_FILE_TOKEN_STORAGE'], '1')
            if args[1:] == ['models']:
                return 'gemini-4-neon-xhigh\tGemini\nclaude-opus-5\tClaude\ngemini-3.8-flash-tiered\tFlash\n'
            self.assertEqual(args[1:], ['usage', '--json'])
            return json.dumps(result)

        def snapshot():
            row = next(r for r in usage.snapshot()['accounts'] if r['id'] == 'antigravity')
            self.assertNotIn('private', json.dumps(row))
            self.assertNotIn(digest, json.dumps(row))
            return row

        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, dict(HOME=home, GOOGLE_API_KEY='private')), \
             patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.lab_inference, 'catalog', return_value=(models, '')), \
             patch.object(usage.time, 'time', return_value=NOW), \
             patch.object(usage.http.client, 'HTTPSConnection') as connect, \
             patch.object(subprocess, 'run', side_effect=omp), \
             patch.object(subprocess, 'check_output', side_effect=command) as query:
            root = Path(home)/'.omp/antigravity-cli'
            binary = root/'bin/1.6.4/agy'
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o700)
            manifest = root/'bin/install.json'
            manifest.write_text('{"version":"1.6.4"}')
            account = root/'gemini'/digest
            (account/'antigravity-cli').mkdir(parents=True)
            (account/'antigravity-cli/antigravity-oauth-token').touch()
            response = connect.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = b'{"paidTier":{"id":"g1-pro-tier"}}'
            row = snapshot()
            self.assertEqual((row['plan'], row['models'], row['remaining']), ('Google AI Pro', selectors[:2], 25))
            self.assertEqual([w['model'] for w in row['windows']], selectors[:1])
            self.assertEqual(row['windows'][0]['expires'], 1801440000)
            result['status'] = 'FAILURE'
            self.assertFalse(snapshot()['manual'])
            query.reset_mock()
            for key in (digest, '../'+identity, None):
                login['identityKey'] = key
                self.assertEqual(snapshot()['models'], [])
            query.assert_not_called()
            manifest.write_text('{"version":"../bin/1.6.4"}')
            self.assertIsNone(usage.agy_binary())

    def test_subject_login_maps_only_one_listed_account_to_native_directory(self):
        rows = dict(accounts=[dict(provider='antigravity-cli', identityKey='account:123')])
        with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, json.dumps(rows))), \
             patch.object(subprocess, 'check_output', return_value='1. AgY@example.org\n') as listed:
            self.assertEqual(usage._usage('omp', True),
                             [('antigravity-cli', sha256(b'email:agy@example.org').hexdigest())])
            listed.return_value = '1. 123\n'
            self.assertEqual(usage._usage('omp', True), [('antigravity-cli', sha256(b'sub:123').hexdigest())])
            listed.return_value = '1. a@example.org\n2. b@example.org\n'
            self.assertEqual(usage._usage('omp', True), [('antigravity-cli', None)])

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

    def test_meta_is_manual_only_even_with_an_old_subscription(self):
        models = ['meta/muse-spark-1.3']
        legacy = report('muse-code', [limit('300m', 81)], tier='Power Usage')
        row = usage._cloud('meta', [legacy], ['muse-code'], models, NOW)
        self.assertFalse(row['manual'] or row['ready'])
        row = usage._cloud('meta', [legacy], [], models, NOW, api_registered=True)
        self.assertTrue(row['manual'])
        self.assertFalse(row['ready'])
        self.assertIsNone(row['remaining'])
        self.assertEqual(row['name'], 'Meta Model API')
        with patch.dict(os.environ, {'META_API_KEY': 'private'}):
            self.assertFalse(usage._cloud('meta', [], [], models, NOW, api_registered=True)['manual'])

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
        self.assertFalse(usage._cloud('antigravity', [], ['antigravity-cli'], agy, NOW)['manual'])
        self.assertFalse(usage._cloud('nvidia', [], [], [], NOW)['manual'])
        self.assertFalse(usage._cloud('nvidia', [], [], ['nvidia/01-ai/yi-large'], NOW)['manual'])
        nim = usage._cloud('nvidia', [], [], ['nvidia/01-ai/yi-large'], NOW, api_registered=True)
        self.assertEqual(nim['plan'], 'OMP API 키 등록됨')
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
        self.assertTrue({'codex', 'claude', 'copilot', 'local', 'meta', 'antigravity', 'nvidia'} <= {r['id'] for r in rows})
        self.assertFalse(any(r['ready'] for r in rows))

    def test_cloud_catalog_gates_brain_and_groups_selectors_once(self):
        selectors = {'claude': 'anthropic/claude-sonnet-5', 'codex': 'openai-codex/gpt-6',
                     'copilot': 'github-copilot/claude-haiku-5.5-1m', 'meta': 'meta/muse-wonder-1.0',
                     'antigravity': 'antigravity-cli/gemini-4-neon',
                     'nvidia': 'nvidia/nvidia/llama-3.1-nemotron-70b-instruct'}
        models = [dict(id=selector) for selector in selectors.values()]
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.lab_inference, 'catalog', return_value=(models,'')) as catalog, \
             patch.object(usage, '_usage', return_value=[]), \
             patch.object(usage, '_api_registered', return_value=True), \
             patch.object(usage.splash_auth, 'profile', return_value=dict(ip='100.64.0.1')), \
             patch.object(usage.local_ai, 'check') as probe:
            rows = usage.snapshot()['accounts']
            catalog.assert_called_once()
            probe.assert_not_called()
        self.assertEqual({row['id']: row['models'] for row in rows if row['models']},
                         {key: [value] for key, value in selectors.items() if key != 'antigravity'})
        self.assertFalse(any(row['ready'] or row['remaining'] is not None for row in rows))
        self.assertEqual({row['id'] for row in rows if row['catalogOnly']}, {'nvidia', 'meta'})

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

    def test_remote_discovery_rechecks_policy_once_and_never_retries_credentials(self):
        ai = usage.local_ai
        profile = dict(ip='100.64.0.1')
        base = usage.splash_auth.base_of(profile)
        catalog = {'providers': {ai.provider(base): ai.entry(base, ['brain-uncensored'], True)}}
        with patch.object(usage.splash_auth, 'profile', return_value=profile), \
             patch.object(ai, 'catalog', return_value=('', catalog)), \
             patch.object(ai, 'allowed', return_value='peer') as allowed, \
             patch.object(ai, 'HTTPConnection') as client, patch.object(ai, 'key', return_value='private'), \
             patch.object(usage.time, 'sleep'):
            conn = client.return_value
            reply = conn.getresponse.return_value
            reply.status = 200
            reply.read.return_value = b'{"data":[{"id":"brain-uncensored"}]}'
            from unittest.mock import Mock
            conn.getresponse.side_effect = [Mock(status=401), ConnectionResetError(), Mock(status=401), reply]
            self.assertTrue(usage._local('omp', None)['ready'])
            self.assertEqual(allowed.call_count, 2)
            conn.getresponse.side_effect = [TimeoutError('private'), TimeoutError('private')]
            row = usage._local('omp', None)
            self.assertFalse(row['ready'])
            self.assertIn('다시 시도', row['reason'])
            self.assertNotIn('private', row['reason'])
            conn.getresponse.side_effect = [Mock(status=401), Mock(status=403)]
            row = usage._local('omp', None)
            self.assertFalse(row['ready'])
            self.assertIn('API 키', row['reason'])
            self.assertNotIn('private', row['reason'])
            self.assertTrue(all(call.args == ('GET', '/v1/models') for call in conn.request.call_args_list))

    def test_public_models_are_visible_but_cannot_enable_manual_assignment(self):
        selector = 'meta/muse-spark-1.3-contributor'
        with patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(usage.lab_inference, 'catalog', return_value=([dict(id=selector, publicOnly=True)], '')), \
             patch.object(usage, '_usage', return_value=[]), patch.object(usage, '_api_registered', return_value=True):
            meta = next(row for row in usage.snapshot()['accounts'] if row['id'] == 'meta')
        self.assertEqual(meta['publicModels'], [selector])
        self.assertEqual(meta['models'], [])
        self.assertFalse(meta['manual'])
        self.assertFalse(meta['ready'])

    def test_usage_scopes_never_change_access_or_expose_omp_metadata(self):
        row = dict(provider='meta', model='private-model', totalRequests=3, totalInputTokens=10,
                   totalCacheReadTokens=2, totalCacheWriteTokens=1, totalOutputTokens=5,
                   totalCost=.375, unpricedRequests=1)
        stats = dict(byModel=[row, dict(row, model='private-other', totalCost=0, unpricedRequests=3),
                              dict(row, provider='nvidia', totalCost=0)],
                     overall=row, byFolder=[dict(row, folder='private-home')])
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home), \
             patch.object(usage.lab_inference, 'executable', return_value='omp'), \
             patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, json.dumps(stats))) as run:
            usage.lab_inference._record('meta', dict(answers=1, requests=1, input=0, output=0, inputs=0,
                                                      outputs=0, priced=0, cost=0))
            snap = usage.unavailable()
            usage.attach_usage(snap, local_only=True)
            run.assert_not_called()
            meta = next(row for row in snap['accounts'] if row['id'] == 'meta')
            self.assertNotIn('ompUsage', meta)
            self.assertIsNone(meta['workbenchUsage']['input'])
            self.assertIsNone(meta['workbenchUsage']['cost'])
            usage.attach_usage(snap, local_only=False)
            self.assertEqual(meta['ompUsage'], dict(requests=6, input=26, output=10, cost=.375, priced=2))
            self.assertEqual(meta['workbenchUsage']['requests'], 1)
            self.assertIsNone(meta['remaining'])
            self.assertFalse(meta['manual'] or meta['ready'])
            nim = next(row for row in snap['accounts'] if row['id'] == 'nvidia')
            self.assertIsNone(nim['ompUsage']['cost'])
            self.assertNotIn('private', json.dumps(snap, allow_nan=False))
            self.assertEqual(usage._omp_totals([row, row]), {})

    def test_selector_rejects_other_providers_and_contributor(self):
        for selector in ['openai/gpt-6', 'github-copilot/copilot-search-a', 'anthropic/gpt-6',
                         'muse-code/muse-spark-1.3', 'meta/muse-wonder-1.0-contributor', 'meta/muse-video-2.0', 'meta/muse-realtime-voice-1.0',
                         'antigravity-cli/gemini-4-carbon-disabled', 'nvidia/../private', 'nvidia/a//b',
                         'openai-codex/gpt-6-contributor', 'maru-private/brain-uncensored', None]:
            self.assertIsNone(usage.provider_id(selector))
