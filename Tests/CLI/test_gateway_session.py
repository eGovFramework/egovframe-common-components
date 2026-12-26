from email.message import Message
from http.client import HTTPConnection
import json
import threading
import unittest

import gateway_session as gateway


class GatewayTests(unittest.TestCase):
    def test_isolated_scope(self):
        with gateway.Session('baze', 'a/one', '공개 질문', self.fail) as session:
            base = dict(model='a/one', messages=[dict(role='system',content='Public'),dict(role='user',content='공개 질문')], stream=True)
            headers = Message()
            headers['Host'] = session.host
            headers['Authorization'] = 'Bearer ' + session.nonce
            def check(**changes):
                session.check('/v1/chat/completions', headers, {**base, **changes})
            check()
            for change in (dict(model='other'),dict(tools=[{'name':'read'}]),dict(stream=False),
                           dict(messages=base['messages'][1:]),
                           dict(messages=[base['messages'][0],{'role':'user','content':'changed'}]),dict(messages=base['messages']*2)):
                with self.assertRaises(ValueError):
                    check(**change)
            headers['Origin'] = 'https://example.org'
            with self.assertRaises(ValueError):
                check()
            del headers['Origin']
            session.expires = 0
            with self.assertRaises(ValueError):
                check()

    def test_paid_turn_cannot_be_replayed(self):
        calls = []
        def send():
            calls.append(True)
            return '승인 답변'
        with gateway.Session('compute-cheap','model','question',send) as s:
            def request(key):
                client = HTTPConnection(s.host, timeout=2)
                thread = threading.Thread(target=s.handle_request)
                thread.start()
                try:
                    client.request('POST','/v1/chat/completions',json.dumps(dict(model='model',stream=True,
                                   messages=[dict(role='system', content='Public'),dict(role='user',content='question')])), {'Authorization':'Bearer '+key})
                    response = client.getresponse()
                    return response.status, response.read()
                finally:
                    client.close()
                    thread.join(3)
            self.assertEqual(request('old')[0],403)
            status, answer = request(s.nonce)
            self.assertEqual(status,200)
            self.assertIn(b'[DONE]',answer)
            self.assertEqual(request(s.nonce)[0],403)
            self.assertEqual(calls,[True])
