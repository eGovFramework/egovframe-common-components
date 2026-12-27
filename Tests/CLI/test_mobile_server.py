from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from email.message import Message
import http.client
import json
import os
from pathlib import Path
import signal
import socket
import tempfile
import threading
import unicodedata
import unittest
from unittest.mock import ANY, Mock, patch

import mobile_server as mobile
import mobile_resume
import spaces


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
        self.root = Path(tmp.name).resolve()
        for setting in (patch.object(mobile_resume.spaces, 'ROOT', self.root/'ledger'),
                        patch.object(mobile.session_permissions.w, 'STATE', self.root/'state'),
                        patch.object(mobile, '_peer', return_value='phone')):
            setting.start()
            self.addCleanup(setting.stop)
        self.server = mobile._Server(HOST, LOGIN)
        self.server.active = lambda: True
        active = patch.object(mobile_resume,'_active_share','')
        active.start()
        self.addCleanup(active.stop)
        mobile_resume.reset(self.server.share)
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
        row = dict(id=PROJECT, name='app', group='personal', path=str(self.root), space='space',permission='개발 권한',
                   personalAllowed=True, predictions=True, running=1, working=0, agents=[agent])
        space = dict(id='hidden-space', project=PROJECT, workspace='space', managed=True,
                     session=mobile_resume.spaces.SESSION, agents=[dict(name='agent', ticket='hidden-ticket')])
        self.snapshot = dict(message='hidden', online=True, spaces=[space],
                             projects=[row, dict(row, id='si', group='si'), dict(row, id='public', group='public')])
        self.spaces.inventory.return_value = self.snapshot
        self.spaces.personal_path.return_value = str(self.root)
        setting = patch.object(mobile.session_permissions, 'predictions_enabled', return_value=True)
        self.predictions = setting.start()
        self.addCleanup(setting.stop)
        self.device = ''
        self.device, self.device_id = self.pair('chat')

    def pair(self, scope):
        code, result = self.request('/api/pair', {})
        self.assertEqual(code, 200)
        row = next(d for d in spaces.command(['mobile','list'])['devices'] if d['code'] == result['code'])
        if scope:
            spaces.command(['mobile','allow',row['id'],scope])
        return result['device'], row['id']

    def approve(self, action, data, headers=None):
        if action == 'resume':
            task = self.request('/api/status', headers=headers)[1]['tasks'][0]
            version = task['version']
        else:
            projects = self.request('/api/state', headers=headers)[1]['projects']
            project = next(p for p in projects if p['id'] == data['project'])
            version = (project if action == 'start' else project['agents'][0])['version']
        code, review = self.request('/api/review/'+action, dict(data, version=version), headers)
        self.assertEqual(code, 200, review)
        return dict(data, request=review['request'])

    def request(self, path, data=None, headers=None, duplicate=None):
        conn = http.client.HTTPConnection(*self.server.server_address, timeout=2)
        try:
            fields = {'Host': HOST, 'X-Forwarded-Host': HOST, 'X-Forwarded-Proto': 'https',
                      'Tailscale-User-Login': LOGIN, 'X-Maru-Device': self.device}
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
        self.assertEqual(mobile._projects({'online':True, 'spaces':[], 'projects':[dict(group='personal',personalAllowed=False)]}),[])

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
        self.assertEqual(self.request('/api/start', body)[0], 400)
        csrf = self.request('/api/connect')[1]['csrf']
        response, updated = self.request('/api/start', self.approve('start', body), {'X-Maru-CSRF': csrf})
        self.assertEqual(response, 200)
        self.assertEqual([p['id'] for p in updated['projects']], [PROJECT])
        self.assertNotIn('hidden', json.dumps(updated))
        self.assertEqual(self.request('/api/review/start', dict(body,kind='shell',version=project['version']))[0], 409)
        self.spaces.start.assert_called_once_with(PROJECT, 'omp','개발 권한',True,check=ANY)

    def test_native_agent_choices_preserve_consent_and_do_not_launch_nim_as_a_binary(self):
        self.spaces.start.return_value = self.snapshot
        self.snapshot['projects'][0].update(permission='직접 승인',predictions=False)
        for kind in ('agy','copilot'):
            body = dict(project=PROJECT,kind=kind,permission='직접 승인',predictions=False)
            self.assertEqual(self.request('/api/start',self.approve('start', body))[0],200)
            self.spaces.start.assert_called_with(PROJECT,kind,'직접 승인',False,check=ANY)
        for kind in ('nvidia','meta','muse'):
            self.assertEqual(self.request('/api/review/start',dict(body,kind=kind,version='invalid'))[0],409)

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
        self.assertEqual(self.request('/api/prompt', body)[0], 400)
        self.assertEqual(self.request('/api/prompt', self.approve('prompt',body)), (200, dict(text='응답', state='done')))
        self.spaces.prompt.side_effect = ValueError('hidden')
        code, result = self.request('/api/prompt', self.approve('prompt',body))
        self.assertEqual(code, 409)
        self.assertNotIn('hidden', result['error'])

    def test_prompt_requires_one_live_personal_destination(self):
        first = self.snapshot['projects'][0]
        other = dict(first, id='b' * 64, space='other', agents=[dict(first['agents'][0], id='second')])
        self.snapshot['projects'].insert(0, other)
        self.snapshot['spaces'].append(dict(self.snapshot['spaces'][0],project=other['id'],workspace='other',
                                            agents=[dict(name='second',ticket='second-ticket')]))
        body = dict(project=PROJECT, agent='second', text='대상 확인')
        version = self.request('/api/state')[1]['projects'][0]['agents'][0]['version']
        self.spaces.prompt.return_value = dict(text='응답', state='done')
        for wrong in (body, dict(body, project='si'), dict(body, agent='missing')):
            code, result = self.request('/api/review/prompt', dict(wrong,version=version))
            self.assertEqual((code, result['delivery']), (403, 'not_sent'))
        body['project'] = other['id']
        first['agents'].append(other['agents'][0])
        self.snapshot['spaces'][0]['agents'].append(dict(name='second',ticket='conflicting-ticket'))
        self.assertEqual(self.request('/api/review/prompt', dict(body,version=version))[0], 403)
        first['agents'].pop()
        other['agents'][0]['state'] = 'working'
        code, result = self.request('/api/review/prompt', dict(body,version=version))
        self.assertEqual((code, result['delivery']), (409, 'not_sent'))
        self.spaces.prompt.assert_not_called()
        other['agents'][0]['state'] = 'done'
        self.assertEqual(self.request('/api/prompt', self.approve('prompt',body))[0], 200)
        self.spaces.prompt.assert_called_once_with(other['id'], 'second', '대상 확인', check=ANY)

    def test_prompt_inventory_failure_is_not_an_uncertain_delivery(self):
        body = self.approve('prompt', dict(project=PROJECT, agent='agent', text='확인'))
        self.spaces.inventory.side_effect = OSError('/hidden/path')
        code, result = self.request('/api/prompt', body)
        self.assertEqual((code, result['delivery']), (503, 'not_sent'))
        self.spaces.prompt.assert_not_called()

    def test_prompt_denial_and_lost_response_have_distinct_safe_guidance(self):
        body = dict(project=PROJECT, agent='agent', text='결과를 확인해줘')
        for attempted, expected, status, guidance in (
                (False, 'not_sent', 400, '전송하지 않았습니다'),
                (True, 'uncertain', 502, '중복 전송하지 말고')):
            self.spaces.prompt.side_effect = mobile.PromptError(attempted, '/hidden/path')
            code, result = self.request('/api/prompt', self.approve('prompt',body))
            self.assertEqual((code, result['delivery']), (status, expected))
            self.assertIn(guidance, result['error'])
            self.assertNotIn('/hidden/path', result['error'])

    def test_device_confirmation_read_scope_and_revocation_hide_sessions(self):
        token, key = self.pair(None)
        headers = {'X-Maru-Device':token}
        self.assertEqual(self.request('/api/status', headers=headers)[0], 403)
        self.assertEqual(self.request('/api/status', headers={'X-Maru-Device':None})[0], 403)
        self.spaces.inventory.assert_not_called()
        spaces.command(['mobile','allow',key,'status'])
        code, view = self.request('/api/status', headers=headers)
        self.assertEqual(code, 200)
        self.assertGreater(view['checked'], 0)
        task, = view['tasks']
        self.assertEqual(set(task), {'id','state','version'})
        for private in ('hidden','app','assistant',PROJECT,str(self.root),'space','history','permission','agent'):
            self.assertNotIn(private, json.dumps(view))
        for path, data in (('/api/state',None), ('/api/files?project=x&q=',None),
                           ('/api/memory',dict(project=PROJECT,action='status')), ('/api/start',{}),
                           ('/api/review/prompt',{}), ('/api/prompt',{}), ('/api/suggest',{})):
            self.assertEqual(self.request(path, data, headers)[0],403)
        body = self.approve('resume', dict(task=task['id']), headers)
        before = mobile_resume.barrier()
        spaces.command(['mobile','revoke',key])
        self.assertNotEqual(before['generation'], mobile_resume.barrier()['generation'])
        for path, data in (('/api/status',None), ('/api/resume',body)):
            code, denied = self.request(path,data,headers)
            self.assertEqual(code,403)
            self.assertNotIn('tasks',denied)
        self.assertEqual(spaces.command(['mobile','list'])['receipts'], [])

    def test_malformed_mobile_rows_refuse_listing_and_updates_without_replacing_file(self):
        file = self.root/'ledger'/'mobile.json'
        state = mobile_resume.relay.read(file)
        device = state['devices'][self.device_id]
        receipt = dict(device=self.device_id, task='task', action='prompt', status='sent', at=1, project='', agent='')
        for section, row in (('devices', {}), ('devices', dict(device, expires='now')),
                             ('devices', dict(device, scope='other')), ('receipts', dict(action='prompt',status='sent')),
                             ('receipts', dict(receipt, task=[])), ('receipts', dict(receipt, at=True))):
            with self.subTest(section=section, row=row):
                data = dict(state)
                data[section] = dict(state[section], test=row)
                mobile_resume.relay.store(file, data)
                original = file.read_bytes()
                for args in (['list'], ['revoke', self.device_id]):
                    with self.assertRaisesRegex(ValueError, '새로고침'):
                        spaces.command(['mobile', *args])
                    self.assertEqual(file.read_bytes(), original)

    def test_killed_server_cannot_restore_grants_or_mark_inflight_successful(self):
        mobile_resume.begin(self.server.share,self.device_id,'pending','prompt','task')
        (self.root/'ledger'/'mobile-owner.lock').touch()
        with patch.object(mobile_resume,'_active_share',''):
            self.assertFalse(mobile_resume.barrier()['active'])
            self.assertTrue(mobile_resume.barrier()['pending'])
            result = spaces.command(['mobile','list'])
            self.assertEqual(result['devices'],[])
            self.assertEqual(result['receipts'][0]['status'],'uncertain')
            spaces.command(['mobile','checked','pending'])
            self.assertFalse(mobile_resume.barrier()['pending'])

    def test_peer_change_and_share_stop_invalidate_old_browser(self):
        with patch.object(mobile,'_peer',return_value='different device'):
            self.assertEqual(self.request('/api/state')[0], 403)
        self.assertEqual(self.request('/api/state')[0], 403)
        self.device, _ = self.pair('chat')
        body = self.approve('prompt',dict(project=PROJECT,agent='agent',text='질문'))
        mobile_resume.reset(self.server.share, stop=True)
        self.assertFalse(mobile_resume.barrier()['active'])
        self.assertEqual(self.request('/api/state')[0],403)
        self.server.share = 'new generation'
        mobile_resume.reset(self.server.share)
        self.assertEqual(self.request('/api/prompt', body)[0],403)
        self.spaces.prompt.assert_not_called()

    def test_two_phones_share_one_revision_lost_reply_reads_only_receipt(self):
        other, _ = self.pair('chat')
        data = dict(project=PROJECT,agent='agent',text='비공개 질문')
        phones = [{'X-Maru-Device':token} for token in (self.device,other)]
        posts = [self.approve('prompt',data,h) for h in phones]
        self.spaces.prompt.return_value = dict(text='비공개 답변', state='done')
        gate = threading.Barrier(2)

        def send(i):
            gate.wait(timeout=2)
            return self.request('/api/prompt',posts[i],phones[i])[0]

        with ThreadPoolExecutor(max_workers=2) as workers:
            codes = list(workers.map(send, range(2)))
        self.assertEqual(sorted(codes), [200,409])
        i = codes.index(200)
        # The client discarded the successful response. A replay is not an execution.
        self.assertEqual(self.request('/api/prompt',posts[i],phones[i])[0],409)
        query = dict(request=posts[i]['request'])
        code, receipt = self.request('/api/receipt',query,phones[i])
        self.assertEqual((code,receipt['delivery']), (200,'sent'))
        self.assertNotIn('비공개',json.dumps(receipt,ensure_ascii=False))
        self.assertNotIn('비공개',(self.root/'ledger'/'mobile.json').read_text())
        self.assertEqual(self.request('/api/receipt',query,phones[1-i])[0],409)
        self.spaces.prompt.assert_called_once()

    def test_unknown_dispatch_remains_blocked_until_local_verification(self):
        body = dict(project=PROJECT,agent='agent',text='질문')
        post = self.approve('prompt',body)
        self.spaces.prompt.side_effect = mobile.PromptError(True,'lost')
        self.assertEqual(self.request('/api/prompt',post)[0],502)
        receipt = dict(request=post['request'])
        self.assertEqual(self.request('/api/receipt',receipt)[1]['delivery'],'uncertain')
        self.assertTrue(mobile_resume.barrier()['pending'])
        self.assertEqual(self.request('/api/prompt',self.approve('prompt',body))[0],409)
        self.spaces.prompt.assert_called_once()
        spaces.command(['mobile','checked',post['request']])
        self.assertFalse(mobile_resume.barrier()['pending'])
        self.assertEqual(self.request('/api/receipt',receipt)[1]['delivery'],'checked')

    def test_replacement_stale_state_cancellation_and_tampering_never_dispatch(self):
        data = dict(project=PROJECT,agent='agent',text='처음 요청')
        for change in ('ticket','state','cancel','expiry','text','policy'):
            body = self.approve('prompt',data)
            if change == 'ticket':
                self.snapshot['spaces'][0]['agents'][0]['ticket'] = 'new'
            elif change == 'state':
                self.snapshot['projects'][0]['agents'][0]['state'] = 'done'
            elif change == 'cancel':
                self.assertEqual(self.request('/api/cancel',dict(request=body['request']))[0],200)
            elif change == 'expiry':
                self.server.reviews[body['request']]['expires'] = 0
            elif change == 'text':
                body['text'] = '다른 요청'
            else:
                mobile.session_permissions._path().write_text('{}')
            with self.subTest(change=change):
                code, result = self.request('/api/prompt',body)
                self.assertEqual((code,result['delivery']), (409,'not_sent'))
        self.spaces.prompt.assert_not_called()

    def test_mobile_memory_hides_blocked_token_and_cleans_legacy_offers(self):
        memory = mobile.space_memory
        memory.status(self.root, 'enable')
        memory.begin(self.root, 'keep', '테스트 이어서')
        secret = 'access_token=synthetic'
        token = memory.begin(self.root, 'agent', secret)
        memory.complete(self.root, 'agent', token, dict(state='blocked', text='확인 필요'))
        file, _ = memory._location(self.root)
        self.assertNotIn('synthetic', file.read_text())
        saved = memory.relay.read(file)
        saved['items']['agent'] = dict(id='old',agent='agent',text=secret,state='pending',at=1)
        saved['items']['keep']['choices'] = [secret, '검사 계속']
        saved['history'] = {'.':secret, 'other':'검사 계속'}
        memory.relay.store(file, saved)
        code, view = self.request('/api/memory', dict(project=PROJECT,action='status'))
        self.assertEqual(code, 200)
        self.assertNotIn('synthetic', str(view))
        item, = view['items']
        self.assertEqual((item['text'], item['choices']), ('테스트 이어서', ['검사 계속']))
        self.assertNotIn('synthetic', file.read_text())
        self.assertEqual(memory.relay.read(file)['history'], {'other':'검사 계속'})

    def test_memory_toggle_requires_matching_review_and_does_not_replay(self):
        state = dict(project=PROJECT,action='status')
        for action in ('enable','disable'):
            view = self.request('/api/memory', state)[1]
            body = dict(project=PROJECT,action=action)
            code, review = self.request('/api/review/memory', dict(body,version=view['version']))
            self.assertEqual(code,200)
            post = dict(body,request=review['request'])
            self.assertEqual(self.request('/api/memory',post)[1]['enabled'], action=='enable')
            self.assertEqual(self.request('/api/memory',post)[0],409)

    def test_offline_approval_that_never_arrived_expires_without_sending(self):
        post = self.approve('prompt',dict(project=PROJECT,agent='agent',text='작성함'))
        query = dict(request=post['request'])
        self.assertEqual(self.request('/api/receipt',query)[1]['delivery'],'processing')
        self.server.reviews[post['request']]['expires'] = 0
        self.assertEqual(self.request('/api/receipt',query)[1]['delivery'],'not_sent')
        self.assertEqual(self.request('/api/prompt',post)[0],409)
        self.spaces.prompt.assert_not_called()

    def test_status_choice_receipt_hides_chat_and_rejects_replay(self):
        task, = self.request('/api/status')[1]['tasks']
        body = self.approve('resume',dict(task=task['id']))
        self.assertEqual(self.request('/api/resume',body)[1]['delivery'],'selected')
        self.assertEqual(self.request('/api/resume',body)[0],409)
        local, = spaces.command(['mobile','list'])['receipts']
        self.assertEqual((local['id'],local['task']), (body['request'], task['id'][:8]))
        self.spaces.prompt.assert_not_called()
        self.spaces.start.assert_not_called()
        self.spaces.select.assert_not_called()

    def test_revocation_during_reply_never_exposes_result(self):
        def revoke(*args, **kwargs):
            spaces.command(['mobile','revoke',self.device_id])
            return dict(text='private',state='done')

        self.spaces.prompt.side_effect = revoke
        post = self.approve('prompt',dict(project=PROJECT,agent='agent',text='질문'))
        code, result = self.request('/api/prompt',post)
        self.assertEqual((code, result['delivery']), (403,'uncertain'))
        self.assertNotIn('text',result)
        self.assertEqual(spaces.command(['mobile','list'])['receipts'][0]['status'],'sent')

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

    def test_file_search_normalizes_only_comparisons(self):
        def nfd(text):
            return unicodedata.normalize('NFD', text)

        for name in (nfd('비밀.py'), '비'+nfd('밀번호.md'), nfd('인증서')+'/App.swift'):
            path = self.root / name
            path.parent.mkdir(exist_ok=True)
            path.touch()
        folder = self.root / nfd('문서')
        folder.mkdir()
        (folder / ('안'+nfd('내.md'))).touch()
        actual = str(next(folder.iterdir()).relative_to(self.root))
        for query in ('', '안내', nfd('안내'), '문서/'+nfd('안내')):
            with self.subTest(query=query):
                self.assertEqual(mobile.files(PROJECT, query), [actual])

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
        self.assertEqual(self.request('/api/files?project=si&q=')[0], 409)


@contextmanager
def browser_session():
    """Serve the real web assets over a temporary loopback-only synthetic transport."""
    session = MobileTests()
    try:
        session.setUp()
        host = '127.0.0.1:' + str(session.server.server_address[1])

        class LocalTransport(mobile._Handler):
            def _authorized(self):
                origin = self.headers.get_all('Origin', [])
                if self.headers.get_all('Host') != [host] or (origin and origin != ['http://' + host]):
                    return False
                self.headers.replace_header('Host', HOST)
                if origin:
                    self.headers.replace_header('Origin', 'https://' + HOST)
                self.headers['X-Forwarded-Host'] = HOST
                self.headers['X-Forwarded-Proto'] = 'https'
                self.headers['Tailscale-User-Login'] = LOGIN
                return super()._authorized()

        session.server.RequestHandlerClass = LocalTransport
        spaces.command(['mobile','revoke',session.device_id])
        session.spaces.prompt.return_value = dict(text='합성 응답',state='done')
        session.spaces.start.return_value = session.snapshot
        with patch.object(mobile_resume.spaces,'inventory',return_value=session.snapshot), \
                patch.object(mobile_resume.spaces,'select') as focus, \
                patch.object(mobile.space_memory,'predict',return_value=[]):
            yield 'http://' + host + '/', session, focus
    finally:
        session.doCleanups()


class BrowserSessionTests(unittest.TestCase):
    def test_loopback_requires_explicit_approval_before_any_snapshot(self):
        with browser_session() as (url, session, _):
            host = url.split('/')[2]
            conn = http.client.HTTPConnection(host, timeout=2)
            try:
                conn.request('GET','/api/status')
                response = conn.getresponse()
                self.assertEqual(response.status,403)
                self.assertNotIn('tasks',json.loads(response.read()))
                session.spaces.inventory.assert_not_called()
            finally:
                conn.close()


class ServeTests(unittest.TestCase):
    def test_unverified_forwarded_device_cannot_borrow_owner_login(self):
        status = dict(STATUS, Self=dict(STATUS['Self'], ID='mac'), Peer={'p':dict(
            ID='phone', PublicKey='public', UserID=7, TailscaleIPs=['100.64.0.5'])})
        fields = Message()
        fields['X-Forwarded-For'] = '100.64.0.5'
        with patch.object(mobile,'_status',return_value=status), patch.object(mobile.os,'stat',return_value=Mock(st_uid=os.getuid())):
            self.assertTrue(mobile._peer(fields,HOST,LOGIN))
            for changes in (dict(UserID=4), dict(Tags=['tag:test']), dict(Expired=True), dict(TailscaleIPs=[])):
                with patch.dict(status['Peer']['p'],changes), self.assertRaises(ValueError):
                    mobile._peer(fields,HOST,LOGIN)
            fields['X-Forwarded-For'] = '100.64.0.5'
            with self.assertRaises(ValueError):
                mobile._peer(fields,HOST,LOGIN)

    def test_direct_local_connection_cannot_impersonate_serve(self):
        with mobile._Server(HOST,LOGIN) as server, socket.create_connection(server.server_address) as client:
            self.assertFalse(server.verify_request(client,client.getsockname()))

    def test_missing_owner_or_certificate_fails_closed(self):
        for status in [dict(STATUS, User={'4': {'LoginName': LOGIN}}), dict(STATUS, CertDomains=[]),
                       dict(STATUS, Self=dict(STATUS['Self'], Tags=['tag:test'])), dict(STATUS, BackendState='Stopped')]:
            with self.assertRaises(ValueError):
                mobile._identity(status)

    def test_foreground_lifetime_and_existing_port_isolation(self):
        root = tempfile.TemporaryDirectory(dir='/tmp')
        self.addCleanup(root.cleanup)
        ledger = patch.object(mobile_resume.spaces,'ROOT',Path(root.name).resolve())
        ledger.start()
        self.addCleanup(ledger.stop)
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
