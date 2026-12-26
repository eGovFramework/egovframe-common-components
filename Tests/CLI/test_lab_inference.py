import asyncio
from concurrent.futures import ThreadPoolExecutor
import os
import tempfile
import sys
import lab_history
import json
import unittest
from unittest.mock import patch

import lab_inference as lab


class InferenceSafety(unittest.TestCase):
    def test_catalog_exact_selectors_and_private_exclusions(self):
        items = [dict(provider=p,id='shared') for p in ['one','two','one']]
        items += [dict(provider='one',id='hidden',name='Muse (C)'),
                  dict(provider='one',id='test-contributor'),dict(provider='one',id='audio',input=['audio']),
                  dict(provider='one',id='embedding',kind='embedding'),
                  dict(provider='one',id='weird',selector='other/weird'),
                  dict(provider='maru-test',id='brain-uncensored'),
                  dict(provider='maru-test',id='local/brain-uncensored')]
        self.assertEqual([row['id'] for row in lab.choices(items)],['one/shared','two/shared','maru-test/brain-uncensored'])

    def test_catalog_environment_requires_exact_registration_or_cloud_provider(self):
        bases = [lab.ai.address(host) for host in ('localhost', '127.0.0.1:18765', '100.80.1.2')]
        providers = {lab.ai.provider(base):lab.ai.entry(base,['vendor/chat'],True) for base in bases}
        items = [dict(provider=name,id='vendor/chat') for name in providers]
        items += [dict(provider=lab.ai.provider(bases[0]),id='missing'),
                  dict(provider='maru-127-0-0-1-9999',id='local'),
                  dict(provider='custom',id='nvidia/chat',name='Meta Model API'),
                  dict(provider='nvidia',id='vendor/chat'), dict(provider='meta',id='muse-ember-1.1')]
        with patch.object(lab.ai,'catalog',return_value=('',dict(providers=providers))):
            rows = lab.choices(items)
        self.assertEqual([row['environment'] for row in rows],
                         ['local','remote','remote','unknown','unknown','unknown','remote','remote'])
        with patch.object(lab.ai,'catalog',side_effect=ValueError('invalid')):
            rows = lab.choices([items[0],items[-1]])
        self.assertEqual([row['environment'] for row in rows],['unknown','remote'])

    def test_registered_server_policy_still_required(self):
        base = 'http://127.0.0.1:8080/v1'
        provider = lab.ai.provider(base)
        entry = lab.ai.entry(base,['demo'],False)
        with patch.object(lab,'executable',return_value=__file__), patch.object(lab.ai,'catalog',return_value=('',{'providers':{provider:entry}})), patch.object(lab.ai.network,'read_profile',return_value=('public',{})):
            with self.assertRaisesRegex(ValueError,'개발환경 프로필'):
                lab.target(provider+'/demo')
            with self.assertRaisesRegex(ValueError,'등록'):
                lab.target(provider+'/other')

    def turn(self,provider='one',stop='stop'):
        message = dict(role='assistant',provider=provider,model='shared',stopReason=stop,
                       content=[dict(type='thinking',text='not public'),dict(type='text',text='answer')],
                       usage=dict(input=5,cacheRead=2,cacheWrite=1))
        return json.dumps(dict(type='message_end',message=message)).encode()+b'\n'

    def test_provider_status_is_actionable_but_never_echoes_body(self):
        for code in (400, 401, 402, 403, 404, 410, 429, 503):
            event = json.loads(self.turn('nvidia', 'error'))
            event['message']['errorMessage'] = f'{code} private prompt and credential'
            with self.assertRaises(lab.ai.ModelUnavailable) as error:
                lab.response(json.dumps(event).encode(), 'nvidia/shared', False)
            self.assertIn(f'NVIDIA NIM · HTTP {code}', str(error.exception))
            self.assertNotIn('private', str(error.exception))
            if code == 410:
                self.assertIn('종료', str(error.exception))

    def test_nim_account_error_is_not_retirement_and_hides_identifiers(self):
        failure = lab.provider_failure('nvidia', {'errorMessage':
            '404 {"detail":"Function abc: Not found for account private-account"}'})
        self.assertIn('계정', str(failure))
        self.assertNotIn('private-account', str(failure))
        self.assertNotIn('종료', str(failure))

    def test_unverified_and_retired_nim_models_cannot_be_selected(self):
        items = [dict(provider='nvidia', id=model) for model in
                 ('meta/llama-3.1-8b-instruct', 'vendor/retired', 'vendor/live', 'nvidia/embed-qa-4')]
        items.append(dict(provider='meta', id='muse-ember-1.1'))
        with patch.object(lab.subprocess, 'run') as run, patch.object(lab, 'nim_models') as catalog:
            run.return_value.stdout = json.dumps(dict(models=items))
            catalog.return_value = {'vendor/live', 'nvidia/embed-qa-4', 'meta/llama-3.1-8b-instruct'}
            self.assertEqual([m['id'] for m in lab.catalog('omp')[0]],
                             ['nvidia/vendor/live', 'meta/muse-ember-1.1'])
            catalog.side_effect = TimeoutError()
            rows, message = lab.catalog('omp')
            self.assertEqual([m['id'] for m in rows], ['meta/muse-ember-1.1'])
            self.assertIn('NVIDIA', message)

    def test_tool_round_trip_and_usage(self):
        result = b'{"type":"tool_execution_end","toolName":"read_evidence","isError":false}\n'
        stream = self.turn(stop='toolUse')+result+self.turn()
        self.assertEqual(lab.response(stream,'one/shared',True),('answer',16,True))
        self.assertFalse(lab.response(self.turn(),'one/shared',True)[2])
        with self.assertRaisesRegex(ValueError,'도구'):
            lab.response(stream,'one/shared',False)
        with self.assertRaisesRegex(ValueError,'도구'):
            lab.response(stream.replace(b'read_evidence',b'bash'),'one/shared',True)

    def test_stream_uses_visible_text_only(self):
        for visible in (True, False):
            event = dict(type='message_update', assistantMessageEvent=dict(
                type='text_delta' if visible else 'thinking_delta', delta='a'))
            stream = json.dumps(event).encode()+b'\n'+self.turn()
            metrics = {}
            code, data, elapsed = asyncio.run(lab.request(
                [sys.executable, '-c', 'import sys;sys.stdout.buffer.write(sys.stdin.buffer.read())'],
                None, stream.decode(), 2, metrics))
            self.assertEqual(code,0)
            self.assertEqual(lab.response(data,'one/shared',False)[0],'answer')
            self.assertEqual('first' in metrics,visible)
            if visible:
                self.assertLessEqual(metrics['first'],elapsed+1)
        trial = dict(ms=250,first=30,output=20)
        result = lab_history.summarize('one/shared',[trial],1,1,0,1)
        self.assertEqual(result['rate'],80)
        self.assertEqual(result['first'],30)
        partial = lab_history.summarize('one/shared',[trial,{'ms':300}],1,1,1,1)
        self.assertIsNone(partial['first'])
        self.assertIsNone(partial['rate'])

    def test_successful_answers_meter_each_omp_turn_once_without_content(self):
        def event(stop, usage):
            row = json.loads(self.turn('nvidia', stop))
            row['message']['usage'] = usage
            return json.dumps(row).encode()+b'\n'

        stream = (event('toolUse', dict(input=11, cacheRead=3, cacheWrite=2, output=7, cost=dict(total=.125)))
                  + b'{"type":"tool_execution_end","toolName":"read_evidence","isError":false}\n'
                  + event('stop', dict(input=2, output=0, cost=dict(total=0))))
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home), \
             patch.object(lab, 'target', return_value='approved'), patch.object(lab, 'executable', return_value='omp'), \
             patch.object(lab, 'request', return_value=(0, stream, 42)) as request:
            model = lab.Model('nvidia/shared', 'approved')
            self.assertEqual(model.ask('private prompt', 'private evidence'), ('answer',18,42,True))
            self.assertIsNone(model.usage['cost'])
            self.assertIsNone(model.usage['output'])
            request.return_value = (1, stream, 42)
            with self.assertRaises(ValueError):
                model.ask('private', 'evidence')
            self.assertEqual(lab.recorded_usage('nvidia'),
                             dict(answers=1, requests=2, input=18, output=7, inputs=2, outputs=1, cost=.125, priced=1))
            path = lab._meter_path('nvidia')
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
            for secret in ('private', 'shared', 'evidence', 'not public'):
                self.assertNotIn(secret, path.read_text())

    def test_usage_writers_serialize_without_lost_updates(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home):
            totals = dict(answers=1, requests=1, input=12, output=3, inputs=1, outputs=1, cost=.25, priced=1)
            with ThreadPoolExecutor(max_workers=4) as pool:
                futures = [pool.submit(lab._record, 'meta', totals) for _ in range(12)]
                for future in futures:
                    future.result()
            self.assertEqual(lab.recorded_usage('meta'), {key: 12 * value for key,value in totals.items()})
            self.assertIsNone(lab.recorded_usage('nvidia'))

    def test_fallback_and_partial_response_never_count(self):
        for stream in (self.turn('two')+self.turn(), self.turn('two'), self.turn(stop='error'), self.turn(stop='toolUse')):
            with self.assertRaises(ValueError):
                lab.response(stream,'one/shared',True)
