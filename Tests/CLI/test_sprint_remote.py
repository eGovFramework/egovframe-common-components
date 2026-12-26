import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

import sprint_remote as remote
import sprint_proposal as proposal


class ProposalTransport(unittest.TestCase):
    def complete(self, message, *, model='chosen', finish='stop'):
        with patch.object(proposal.ai, 'allowed'), patch.object(proposal.ai, 'HTTPConnection') as http:
            client = http.return_value
            response = client.getresponse.return_value
            response.status = 200
            response.read.return_value = json.dumps(dict(
                model=model, choices=[dict(finish_reason=finish, message=message)])).encode()
            try:
                return proposal.complete('http://127.0.0.1:8080/v1', 'chosen', False, '스프린트 개선안')
            finally:
                self.assertEqual(client.request.call_count, 1)
                body = json.loads(client.request.call_args.args[2])
                schema = body['response_format']['json_schema']['schema']
                patch_schema = schema['properties']['changes']['items']
                fields = patch_schema['properties']
                self.assertFalse(patch_schema['additionalProperties'])
                self.assertEqual(set(patch_schema['required']), set(fields))
                self.assertEqual(fields['kind']['enum'], ['create'])
                self.assertEqual(fields['target']['enum'], [0])
                self.assertEqual(fields['dependencies']['items']['type'], 'integer')
                self.assertEqual(body['model'], 'chosen')

    def test_final_content_is_not_mixed_with_reasoning(self):
        answer = '{"changes":[{"id":1}]}'
        for content in (answer, [dict(type='text', text=answer)]):
            self.assertEqual(self.complete(dict(content=content, reasoning_content='{"changes":[]}')), answer)

    def test_incomplete_or_ambiguous_answers_are_not_retried(self):
        part = dict(type='text', text='{}')
        for message in (dict(content=None, reasoning_content='{}'), dict(content=[part, part]),
                        dict(content=[dict(type='reasoning', text='{}')]), dict(content='{}', refusal='no'),
                        dict(content='{}', tool_calls=[{}]), dict(content='{}', function_call={'name': 'x'})):
            with self.assertRaises(ValueError):
                self.complete(message)
        with self.assertRaises(ValueError):
            self.complete(dict(content='{}'), finish='length')
        with self.assertRaises(ValueError):
            self.complete(dict(content='{}'), model='other')


class KnowledgeTransport(unittest.TestCase):
    def test_knowledge_and_expert_use_distinct_non_mutating_schemas(self):
        base = 'http://127.0.0.1:8080/v1'
        providers = {proposal.ai.provider(base): proposal.ai.entry(base, ['demo'], False)}
        with patch.object(proposal.ai, 'catalog', return_value=(None, dict(providers=providers))), \
             patch.object(proposal.ai, 'allowed'), patch.object(proposal.ai, 'HTTPConnection') as http:
            target, = proposal.models('')['models']
            request = dict(confirmed=True, knowledge=True, project='', target=target, localOnly=True)
            client = http.return_value
            response = client.getresponse.return_value
            response.status = 200
            for prefix, field in [('지식관리시스템 · 선택 근거로 질문\n', 'answer'), ('전문가시스템 · 판정 설명\n', 'explanation')]:
                if field == 'explanation':
                    with self.assertRaises(ValueError):
                        proposal.generate(dict(request, prompt=prefix + '검토일은?'))
                    request['target'], = proposal.models('', expert=True)['models']
                content = json.dumps({field: '금요일입니다.', 'citations': [1]})
                response.read.return_value = json.dumps(dict(
                    model='demo', choices=[dict(finish_reason='stop', message=dict(content=content))])).encode()
                self.assertEqual(proposal.generate(dict(request, prompt=prefix + '검토일은?'))['answer'], content)
                schema = json.loads(client.request.call_args.args[2])['response_format']['json_schema']['schema']
                self.assertEqual(set(schema['required']), {field, 'citations'})
                self.assertEqual(set(schema['properties']), {field, 'citations'})
                self.assertFalse(schema['additionalProperties'])
                self.assertEqual(schema['properties']['citations']['items']['minimum'], 1)
            with self.assertRaises(ValueError):
                proposal.generate(dict(request, prompt='스프린트 개선안'))
            with self.assertRaises(ValueError):
                proposal.generate(dict(request, knowledge=False, prompt=proposal.QUESTION_PREFIX))
            self.assertEqual(client.request.call_count, 2)

    def test_inbox_catalog_is_local_and_approval_pins_registration(self):
        base = 'http://127.0.0.1:8080/v1'
        forwarded = 'http://127.0.0.1:18765/v1'
        providers = {proposal.ai.provider(url): proposal.ai.entry(url, ['demo'], False)
                     for url in (base, forwarded)}
        with patch.object(proposal.ai, 'catalog', return_value=(None, dict(providers=providers))), \
             patch.object(proposal.lab, 'catalog') as external, patch.object(proposal, 'complete') as complete:
            model, = proposal.models('')['models']
            external.assert_not_called()
            self.assertEqual(model['location'], '이 Mac')
            request = dict(knowledge=True, project='', target=model, prompt=proposal.QUESTION_PREFIX, localOnly=True)
            with self.assertRaises(ValueError):
                proposal.generate(request)
            providers[proposal.ai.provider(base)] = proposal.ai.entry(base, ['demo', 'changed'], False)
            with self.assertRaises(ValueError):
                proposal.generate(dict(request, confirmed=True))
            complete.assert_not_called()

    def test_paid_knowledge_models_require_current_catalog_and_explicit_external_approval(self):
        choices = [dict(id=name, label=name) for name in ('meta/muse-ember-1.1', 'nvidia/google/gemma-3-4b-it')]
        with patch.dict(proposal.os.environ, {}, clear=True), \
             patch.object(proposal, 'knowledge_scope', return_value=('approved', True)), \
             patch.object(proposal.network, 'read_profile', return_value=('personal', {})), \
             patch.object(proposal.ai, 'require_online'), \
             patch.object(proposal.lab, 'target', return_value='pinned'), \
             patch.object(proposal.lab, 'catalog', return_value=(choices, '')), \
             patch.object(proposal.ai, 'catalog', return_value=(None, dict(providers={}))), \
             patch.object(proposal.lab, 'Model') as model:
            targets = proposal.models('/project', expert=True)['models']
            self.assertEqual([t['id'] for t in targets], [c['id'] for c in choices])
            for target in targets:
                self.assertIn('과금', target['location'])
                request = dict(knowledge=True, confirmed=True, project='/project', target=target,
                               prompt=proposal.EXPLANATION_PREFIX, localOnly=False)
                with self.assertRaises(ValueError):
                    proposal.generate(dict(request, localOnly=True))
                with patch.dict(proposal.os.environ, {'CUSTOM_BASE_URL':'https://example.invalid'}):
                    with self.assertRaises(ValueError):
                        proposal.generate(request)
                with patch.object(proposal.lab, 'catalog', return_value=([], '')):
                    with self.assertRaises(proposal.ai.ModelUnavailable):
                        proposal.generate(request)
                model.assert_not_called()
                model.return_value.ask.return_value = ('approved',)
                self.assertEqual(proposal.generate(request)['answer'], 'approved')
                model.assert_called_once_with(target['id'], 'pinned')
                model.reset_mock()

    def test_session_revocation_and_custom_subscription_override_stop_delivery(self):
        selector = 'openai-codex/gpt-5'
        choice = dict(id=selector, label='Codex')
        providers = {}
        with patch.dict(proposal.os.environ, {}, clear=True), \
             patch.object(proposal, 'knowledge_scope', return_value=('approved', True)) as scope, \
             patch.object(proposal.network, 'read_profile', return_value=('personal', {})), \
             patch.object(proposal.lab, 'target', return_value='pinned'), \
             patch.object(proposal.lab, 'catalog', return_value=([choice], '')), \
             patch.object(proposal.ai, 'catalog', return_value=(None, dict(providers=providers))), \
             patch.object(proposal.lab, 'Model') as model:
            target, = proposal.models('/project')['models']
            request = dict(knowledge=True, confirmed=True, project='/project', target=target,
                           prompt=proposal.QUESTION_PREFIX, localOnly=False)
            scope.return_value = ('changed', False)
            with self.assertRaises(ValueError):
                proposal.generate(request)
            scope.return_value = ('approved', True)
            providers['openai-codex'] = {'baseUrl': 'https://example.invalid'}
            with self.assertRaises(ValueError):
                proposal.generate(request)
            model.assert_not_called()


class SelectiveRead(unittest.TestCase):
    def test_account_version_and_target_are_checked_before_post(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            q = dict(service='GitLab',host='gitlab.com',token='fixture',workspace='321',target='4',
                     project=str(root),action='preview',account='1',approval=str(uuid4()),text='작성한 답글')
            posts = []
            def api(host, token, path, body, headers):
                if path.endswith('/user'):
                    return dict(id=1)
                if path.endswith('/notes'):
                    posts.append((path,body))
                    return dict(id=50)
                return dict(id=2,title='issue',description='problem',state='open',updated_at='yesterday',web_url='')
            with patch.object(remote.network,'read_profile',return_value=('personal',{})), \
                 patch.object(remote.portfolio,'personal_project',return_value=True), \
                 patch.object(remote.portfolio,'candidates',return_value=[('personal',root)]), \
                 patch.object(remote,'request',side_effect=api):
                preview=remote.run(q)
                self.assertIn('problem',preview['body'])
                q.update(action='publish',version=preview['version'])
                with self.assertRaises(ValueError):
                    remote.run(dict(q,target='9'))
                with self.assertRaises(remote.RemoteProblem):
                    remote.run(dict(q,account='2'))
                with self.assertRaises(ValueError):
                    remote.run(dict(q,host='example.org'))
                self.assertEqual(posts,[])
                self.assertEqual(remote.run(q)['result'],'50')
                self.assertEqual(posts,[('/api/v4/projects/321/issues/4/notes',{'body':q['text']})])

    def test_no_redirect_or_path_traversal(self):
        for value in ('..','../../a','a/b','a?b','x#q','a\nb'):
            with self.assertRaises(ValueError):
                remote.identifier(value)
        with patch.object(remote.http.client,'HTTPSConnection') as http:
            http.return_value.getresponse.return_value.status=302
            with self.assertRaises(remote.RemoteProblem):
                remote.request('graph.microsoft.com','fixture','/v1.0/me')
            self.assertEqual(http.call_count,1)

    def test_private_evidence_cannot_fall_back_to_subscription(self):
        q=dict(confirmed=True, localOnly=True, project='',prompt='스프린트 개선안',target=dict(id='a/b',location='외부 구독 모델'))
        with patch.object(proposal.network,'read_profile',return_value=('personal',{})), patch.object(proposal.lab,'Model') as model:
            with self.assertRaises(ValueError):
                proposal.generate(q)
            model.assert_not_called()
