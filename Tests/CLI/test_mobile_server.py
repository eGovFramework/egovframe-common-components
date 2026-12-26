import http.client
import json
import os
from pathlib import Path
import signal
import socket
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

import mobile_server as mobile


DOMAIN = 'maru.tail.test'
HOST = DOMAIN + ':8443'
LOGIN = 'owner@example.test'
PROJECT = 'a' * 64
STATUS = {'BackendState': 'Running', 'Self': {'DNSName': DOMAIN + '.', 'UserID': 7},
          'CertDomains': [DOMAIN], 'User': {'7': {'LoginName': LOGIN}, '4': {'LoginName': 'other'}}}


class MobileTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir='/tmp')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.server = mobile._Server(HOST, LOGIN)
        peer = patch.object(mobile, '_from_tailscale', return_value=True)
        peer.start()
        self.addCleanup(peer.stop)
        self.addCleanup(self.server.server_close)
        thread = threading.Thread(target=self.server.serve_forever, args=(0.01,), daemon=True)
        thread.start()
        self.addCleanup(thread.join, 1)
        self.addCleanup(self.server.shutdown)
        backend = patch.object(mobile, 'herdr_spaces', autospec=True)
        self.spaces = backend.start()
        self.spaces.READY = {'idle', 'done'}
        self.addCleanup(backend.stop)
        agent = dict(id='agent', name='assistant', kind='omp', state='idle', history='hidden')
        row = dict(id=PROJECT, name='app', group='personal', path='/hidden', space='space',permission='개발 권한',
                   predictions=True, running=1, working=0, agents=[agent])
        self.snapshot = dict(message='hidden', online=True, projects=[row, dict(row, id='si', group='si'),
                                                                    dict(row, id='public', group='public')])
        self.spaces.inventory.return_value = self.snapshot
        self.spaces.personal_path.return_value = str(self.root)
        setting = patch.object(mobile.session_permissions, 'predictions_enabled', return_value=True)
        self.predictions = setting.start()
        self.addCleanup(setting.stop)

    def request(self, path, data=None, headers=None, duplicate=None):
        conn = http.client.HTTPConnection(*self.server.server_address, timeout=2)
        try:
            fields = {'Host': HOST, 'X-Forwarded-Host': HOST, 'X-Forwarded-Proto': 'https',
                      'Tailscale-User-Login': LOGIN}
            body = None
            if data is not None:
                body = json.dumps(data).encode()
                fields.update({'Content-Type': 'application/json', 'Content-Length': str(len(body)),
                               'Origin': 'https://' + HOST, 'X-Maru-CSRF': self.server.csrf})
            fields.update(headers or {})
            conn.putrequest('GET' if data is None else 'POST', path, skip_host=True)
            for key, value in fields.items():
                if value is not None:
                    conn.putheader(key, value)
            if duplicate:
                conn.putheader(duplicate, fields[duplicate])
            conn.endheaders(body)
            response = conn.getresponse()
            self.assertEqual(response.getheader('Cache-Control'), 'no-store')
            self.assertIn("frame-ancestors 'none'", response.getheader('Content-Security-Policy'))
            raw = response.read()
            if response.headers.get_content_type() == 'application/json':
                return response.status, json.loads(raw)
            return response.status, response.headers.get_content_type()
        finally:
            conn.close()

    def test_owner_only_including_assets_and_duplicate_identity(self):
        for key, value in [('Host', 'evil'), ('X-Forwarded-Host', 'evil'), ('X-Forwarded-Proto', 'http'),
                           ('Tailscale-User-Login', None), ('Tailscale-User-Login', 'other'),
                           ('Tailscale-Funnel-Request', '?1'), ('Origin', 'null')]:
            with self.subTest(key=key, value=value):
                self.assertEqual(self.request('/api/state', headers={key: value})[0], 403)
        self.assertEqual(self.request('/sw.js', duplicate='Tailscale-User-Login')[0], 403)
        self.spaces.inventory.assert_not_called()
        self.assertEqual(self.request('/../spaces.py')[0], 404)
        self.assertEqual(self.request('/manifest.webmanifest'), (200, 'application/manifest+json'))
        self.assertEqual(self.request('/sw.js'), (200, 'text/javascript'))

    def test_display_category_cannot_publish_a_restricted_project(self):
        self.assertEqual(mobile._projects({'projects':[dict(group='personal',personalAllowed=False)]}),[])

    def test_state_and_agent_creation_share_personal_projection(self):
        self.spaces.start.return_value = self.snapshot
        code, state = self.request('/api/state')
        self.assertEqual(code, 200)
        self.assertEqual([p['id'] for p in state['projects']], [PROJECT])
        self.assertNotIn('hidden', json.dumps(state))
        self.assertNotIn('path', state['projects'][0])
        project = state['projects'][0]
        body = dict(project=PROJECT, kind='omp', permission=project['permission'])
        self.assertEqual(self.request('/api/start', body)[0],400)
        for invalid in (None, 'false', 0, 1):
            self.assertEqual(self.request('/api/start', dict(body,predictions=invalid))[0],400)
        body['predictions'] = project['predictions']
        self.assertEqual(self.request('/api/start', body, {'X-Maru-CSRF': state['csrf']}), (200, state))
        self.assertEqual(self.request('/api/start', dict(body,kind='shell'))[0], 400)
        self.spaces.start.assert_called_once_with(PROJECT, 'omp','개발 권한',True)

    def test_native_agent_choices_preserve_consent_and_do_not_launch_nim_as_a_binary(self):
        self.spaces.start.return_value = self.snapshot
        for kind in ('agy','copilot'):
            body = dict(project=PROJECT,kind=kind,permission='직접 승인',predictions=False)
            self.assertEqual(self.request('/api/start',body)[0],200)
            self.spaces.start.assert_called_with(PROJECT,kind,'직접 승인',False)
        for kind in ('nvidia','meta','muse'):
            self.assertEqual(self.request('/api/start',dict(body,kind=kind))[0],400)

    def test_rejected_writes_never_dispatch(self):
        body = dict(project=PROJECT, agent='agent', text='설명해 주세요')
        for key, value, status in [('X-Maru-CSRF', None, 403), ('X-Maru-CSRF', 'wrong', 403),
                                   ('Origin', None, 403), ('Origin', 'https://elsewhere', 403),
                                   ('Content-Length', '32769', 413), ('Content-Type', 'text/plain', 415),
                                   ('Transfer-Encoding', 'chunked', 400)]:
            with self.subTest(key=key):
                code, result = self.request('/api/prompt', body, {key: value})
                self.assertEqual((code, result['delivery']), (status, 'not_sent'))
        self.assertEqual(self.request('/api/prompt', body, duplicate='Content-Length')[0], 400)
        self.assertEqual(self.request('/api/prompt', dict(body, keys='Enter'))[0], 400)
        self.assertEqual(self.request('/api/prompt', dict(body, text=['x']))[0], 400)
        self.spaces.prompt.assert_not_called()
        self.spaces.prompt.return_value = dict(text='응답', state='done', history='hidden')
        self.assertEqual(self.request('/api/prompt', body), (200, dict(text='응답', state='done')))
        self.spaces.prompt.side_effect = ValueError('hidden')
        code, result = self.request('/api/prompt', body)
        self.assertEqual(code, 400)
        self.assertNotIn('hidden', result['error'])

    def test_prompt_requires_one_live_personal_destination(self):
        first = self.snapshot['projects'][0]
        other = dict(first, id='b' * 64, space='other', agents=[dict(first['agents'][0], id='second')])
        self.snapshot['projects'].insert(0, other)
        body = dict(project=PROJECT, agent='second', text='대상 확인')
        self.spaces.prompt.return_value = dict(text='응답', state='done')
        for wrong in (body, dict(body, project='si'), dict(body, agent='missing')):
            code, result = self.request('/api/prompt', wrong)
            self.assertEqual((code, result['delivery']), (403, 'not_sent'))
        body['project'] = other['id']
        first['agents'].append(other['agents'][0])
        self.assertEqual(self.request('/api/prompt', body)[0], 403)
        first['agents'].pop()
        other['agents'][0]['state'] = 'working'
        code, result = self.request('/api/prompt', body)
        self.assertEqual((code, result['delivery']), (409, 'not_sent'))
        self.spaces.prompt.assert_not_called()
        other['agents'][0]['state'] = 'done'
        self.assertEqual(self.request('/api/prompt', body)[0], 200)
        self.spaces.prompt.assert_called_once_with(other['id'], 'second', '대상 확인')

    def test_prompt_inventory_failure_is_not_an_uncertain_delivery(self):
        self.spaces.inventory.side_effect = OSError('/hidden/path')
        code, result = self.request('/api/prompt', dict(project=PROJECT, agent='agent', text='확인'))
        self.assertEqual((code, result['delivery']), (503, 'not_sent'))
        self.spaces.prompt.assert_not_called()

    def test_prompt_denial_and_lost_response_have_distinct_safe_guidance(self):
        body = dict(project=PROJECT, agent='agent', text='결과를 확인해줘')
        for attempted, expected, status, guidance in (
                (False, 'not_sent', 400, '전송하지 않았습니다'),
                (True, 'uncertain', 502, '중복 전송하지 말고')):
            self.spaces.prompt.side_effect = mobile.PromptError(attempted, '/hidden/path')
            code, result = self.request('/api/prompt', body)
            self.assertEqual((code, result['delivery']), (status, expected))
            self.assertIn(guidance, result['error'])
            self.assertNotIn('/hidden/path', result['error'])

    def test_suggestions_require_personal_agent_and_do_not_send_prompts(self):
        data = dict(project=PROJECT, agent='agent', previous='처음', reply='응답', draft='다음')
        choices = ['다음 제안', '다음 검증을 알려줘']
        with patch.object(mobile.space_memory, 'predict', return_value=choices) as suggest:
            self.assertEqual(self.request('/api/suggest', dict(data, project='si'))[0], 403)
            self.assertEqual(self.request('/api/suggest', dict(data, agent='other'))[0], 403)
            self.assertEqual(self.request('/api/suggest', data), (200, {'suggestions': choices}))
            suggest.assert_called_once_with(str(self.root),'agent','처음', '응답', '다음')
        self.spaces.prompt.assert_not_called()

    def test_disabled_predictions_are_reported_and_never_computed(self):
        self.predictions.return_value = False
        self.snapshot['projects'][0]['predictions'] = False
        data = dict(project=PROJECT, agent='agent', previous='처음', reply='응답', draft='')
        self.assertIs(self.request('/api/state')[1]['predictions'], False)
        with patch.object(mobile.space_memory, 'predict') as suggest:
            self.assertEqual(self.request('/api/suggest', data), (200, {'suggestions': []}))
            self.assertEqual(self.request('/api/suggest', dict(data, project='si'))[0], 403)
            suggest.assert_not_called()

    def test_file_search_never_walks_links_hidden_or_sensitive_paths(self):
        for path in ['src/App.swift', 'README.md', '.git/info.py', 'secret.py', 'keys/data.ts',
                     'node_modules/package.js', 'unsafe\nname.py', '.env', 'credentials.json', 'tls.pem']:
            file = self.root / path
            file.parent.mkdir(exist_ok=True)
            file.touch()
        (self.root / 'alias.py').symlink_to('src/App.swift')
        (self.root / 'linked').symlink_to('src')
        self.assertEqual(mobile.files(PROJECT, ''), ['README.md', 'src/App.swift'])
        self.assertEqual(self.request(f'/api/files?project={PROJECT}&q=app'), (200, {'files': ['src/App.swift']}))
        self.spaces.personal_path.side_effect = ValueError('hidden')
        self.assertEqual(self.request('/api/files?project=si&q=')[0], 400)


class ServeTests(unittest.TestCase):
    def test_direct_local_connection_cannot_impersonate_serve(self):
        with mobile._Server(HOST,LOGIN) as server, socket.create_connection(server.server_address) as client:
            self.assertFalse(server.verify_request(client,client.getsockname()))

    def test_missing_owner_or_certificate_fails_closed(self):
        for status in [dict(STATUS, User={'4': {'LoginName': LOGIN}}), dict(STATUS, CertDomains=[]),
                       dict(STATUS, Self=dict(STATUS['Self'], Tags=['tag:test'])), dict(STATUS, BackendState='Stopped')]:
            with self.assertRaises(ValueError):
                mobile._identity(status)

    def test_foreground_lifetime_and_existing_port_isolation(self):
        existing = {'TCP': {'8443': {}}, 'Foreground': {'other': {'TCP': {'8444': {}}}},
                    'AllowFunnel': {DOMAIN + ':8445': True}}
        host = DOMAIN + ':8446'
        for stop in ('parent', 'signal'):
            child = Mock()
            child.poll.return_value = None
            parent = [44]
            events = []

            def launch(args, **kwargs):
                self.assertEqual(args[1:3], ['serve', '--https=8446'])
                self.assertTrue(kwargs['start_new_session'])
                self.assertRegex(args[3],r'^http://127\.0\.0\.1:\d+$')
                events.append(args[3])
                return child

            def status(*args):
                if not args:
                    return STATUS
                if not events:
                    return existing
                site = {'Handlers': {'/': {'Proxy': events[0]}}}
                return {'Foreground': {'own': {'TCP': {'8446': {'HTTPS': True}}, 'Web': {host: site}}}}

            def ready(url):
                events.append(url)
                if stop == 'parent':
                    parent[0] = 1
                else:
                    signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)

            old = signal.getsignal(signal.SIGTERM)
            with patch.object(mobile, '_status', side_effect=status), patch.object(os, 'getppid', lambda: parent[0]), \
                    patch.object(mobile.subprocess, 'Popen', side_effect=launch), patch.object(os,'killpg') as stopgroup:
                mobile.serve(ready)
            self.assertEqual(events[1:], ['https://' + host + '/'])
            with self.assertRaises(OSError):
                socket.create_connection(('127.0.0.1',int(events[0].split(':')[-1])),timeout=1)
            self.assertEqual(signal.getsignal(signal.SIGTERM), old)
            stopgroup.assert_called_once_with(child.pid,signal.SIGINT)
            child.wait.assert_called_once()

    def test_wrong_target_and_funnel_never_mark_ready(self):
        site = {'Handlers': {'/': {'Proxy': 'unix:/other'}}}
        config = {'Foreground': {'session': {'Web': {HOST: site}, 'TCP': {'8443': {'HTTPS': True}}}}}
        self.assertFalse(mobile._published(config, HOST, 'unix:/ours'))
        config['AllowFunnel'] = {HOST: True}
        self.assertFalse(mobile._published(config, HOST, 'unix:/other'))


if __name__ == '__main__':
    unittest.main()
