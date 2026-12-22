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

    def test_registered_server_policy_still_required(self):
        base = 'http://127.0.0.1:8080/v1'
        provider = lab.ai.provider(base)
        entry = lab.ai.entry(base,['demo'],False)
        with patch.object(lab,'executable',return_value=__file__), patch.object(lab.ai,'catalog',return_value=('',{'providers':{provider:entry}})), patch.object(lab.ai.network,'read_profile',return_value=('public',{})):
            with self.assertRaisesRegex(ValueError,'개인 프로필'):
                lab.target(provider+'/demo')
            with self.assertRaisesRegex(ValueError,'등록'):
                lab.target(provider+'/other')

    def turn(self,provider='one',stop='stop'):
        message = dict(role='assistant',provider=provider,model='shared',stopReason=stop,
                       content=[dict(type='thinking',text='not public'),dict(type='text',text='answer')],
                       usage=dict(input=5,cacheRead=2,cacheWrite=1))
        return json.dumps(dict(type='message_end',message=message)).encode()+b'\n'

    def test_tool_round_trip_and_usage(self):
        result = b'{"type":"tool_execution_end","toolName":"read_evidence","isError":false}\n'
        stream = self.turn(stop='toolUse')+result+self.turn()
        self.assertEqual(lab.response(stream,'one/shared',True),('answer',16,True))
        self.assertFalse(lab.response(self.turn(),'one/shared',True)[2])
        with self.assertRaisesRegex(ValueError,'도구'):
            lab.response(stream,'one/shared',False)
        with self.assertRaisesRegex(ValueError,'도구'):
            lab.response(stream.replace(b'read_evidence',b'bash'),'one/shared',True)

    def test_fallback_and_partial_response_never_count(self):
        for stream in (self.turn('two')+self.turn(), self.turn('two'), self.turn(stop='error'), self.turn(stop='toolUse')):
            with self.assertRaises(ValueError):
                lab.response(stream,'one/shared',True)
