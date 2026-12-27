import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import model_access as access
import public_tasks as public
import sprint_proposal as proposal


class ModelAccessTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        for change in [patch.object(access, 'PATH', Path(folder.name)/'access.json'),
                       patch.dict(os.environ, {}, clear=True),
                       patch.object(public.ai, 'catalog', return_value=(None, {'providers': {}}))]:
            change.start()
            self.addCleanup(change.stop)
        self.selector = 'meta/muse-ember-1.1'

    def test_public_ceiling_cannot_be_lifted_by_a_saved_rule(self):
        items = [dict(provider='meta', id='muse-spark-1.3-contributor'),
                 dict(provider='github-copilot', id='gpt-5.6-luna-free-auto'),
                 dict(provider='custom', id='model:free'), dict(provider='custom', id='chat-Contribution')]
        self.assertEqual(public.lab.choices(items), [])
        for item in items:
            selector = item['provider']+'/'+item['id']
            self.assertTrue(access.permits(selector, 'public'))
            self.assertTrue(public.lab.choices([item], include_public=True)[0]['publicOnly'])
            with self.assertRaises(ValueError):
                access.save(selector, dict(publicOnly=False, areas=['expert']), access.revision({}))
            for area in ('knowledge', 'expert', 'sprint', 'collaboration'):
                self.assertFalse(access.permits(selector, area))

    def test_public_labels_are_not_project_models_and_missing_meta_access_is_actionable(self):
        for name in ('기여용 무료 모델', 'Muse (C)', 'Chat Free'):
            row = dict(provider='custom', id='opaque', name=name)
            self.assertFalse(public.lab.choices([row]))
            self.assertTrue(public.lab.choices([row], include_public=True)[0]['publicOnly'])
        failure = public.lab.provider_failure('meta', {'errorMessage': '404 The requested model was not found. private-id'})
        self.assertIn('접근 권한', str(failure))
        self.assertNotIn('private-id', str(failure))

    def test_independent_expert_knowledge_and_stale_approval(self):
        row = dict(id=self.selector, label='Meta')
        with patch.object(proposal, 'knowledge_scope', return_value=('scope', True)), \
             patch.object(public.lab, 'catalog', return_value=([row], '')), \
             patch.object(public.lab, 'target', return_value='target'), patch.object(public.lab, 'Model') as transport:
            target, = proposal.models('/repo')['models']
            access.save(self.selector, dict(publicOnly=False, areas=['expert']), access.revision({}))
            self.assertEqual(proposal.models('/repo')['models'], [])
            self.assertEqual(proposal.models()['models'], [])
            expert, = proposal.models('/repo', expert=True)['models']
            self.assertEqual(expert['id'], target['id'])
            self.assertNotEqual(expert['approval'], target['approval'])
            with self.assertRaises(ValueError):
                access.save(self.selector, dict(publicOnly=False, areas=['knowledge']), access.revision({}))
            with self.assertRaises(public.ai.ModelUnavailable):
                proposal.generate(dict(prompt=proposal.QUESTION_PREFIX+'private', confirmed=True, project='/repo',
                                       knowledge=True, target=target, localOnly=False))
            transport.assert_not_called()

    def test_same_area_needs_new_approval_after_scope_edit(self):
        base = public.ai.address('localhost')
        provider = public.ai.provider(base)
        selector = provider + '/demo'
        with patch.object(public.ai, 'catalog', return_value=(None, {'providers': {provider: public.ai.entry(base, ['demo'], False)}})), \
             patch.object(proposal, 'complete') as transport:
            row, = proposal.models('')['models']
            access.save(selector, dict(publicOnly=False, areas=['knowledge']), access.revision({}))
            with self.assertRaises(ValueError):
                proposal.generate(dict(prompt=proposal.QUESTION_PREFIX+'private', confirmed=True, project='',
                                       knowledge=True, target=row, localOnly=True))
            transport.assert_not_called()

    def test_corrupt_settings_block_delivery(self):
        access.PATH.write_text('{"version":1,"rules":{"meta/demo":{"areas":"public"}}}')
        self.assertFalse(access.permits(self.selector, 'knowledge'))
        self.assertFalse(access.permits(self.selector, 'collaboration'))
        self.assertFalse(access.permits(self.selector, 'public'))

    def test_version_requires_integer_one_before_dispatch_or_save(self):
        for version in ('true', '1.0', '1e0'):
            with self.subTest(version=version):
                original = '{"version":' + version + ',"rules":{}}'
                access.PATH.write_text(original)
                for area in access.AREAS:
                    self.assertFalse(access.permits(self.selector, area))
                with self.assertRaises(ValueError):
                    access.save(self.selector, dict(publicOnly=False, areas=['expert']), access.revision({}))
                self.assertEqual(access.PATH.read_text(), original)
        access.PATH.write_text('{"version":1,"rules":{}}')
        self.assertTrue(access.permits(self.selector, 'expert'))

    def test_duplicate_keys_deny_all_areas_and_preserve_original_on_save(self):
        for original in (
            '{"version":1,"rules":{"meta/a":{"publicOnly":false,"areas":[]}},"rules":{}}',
            '{"version":1,"rules":{"meta/a":{"publicOnly":false,"areas":[]},"meta/a":{"publicOnly":false,"areas":["expert"]}}}',
            '{"version":1,"rules":{"meta/a":{"publicOnly":false,"areas":[],"\\u0061reas":["expert"]}}}',
        ):
            with self.subTest(original=original):
                access.PATH.write_text(original)
                for area in access.AREAS:
                    self.assertFalse(access.permits(self.selector, area))
                with self.assertRaisesRegex(ValueError, '중복'):
                    access.save(self.selector, dict(publicOnly=False, areas=['expert']), access.revision({}))
                self.assertEqual(access.PATH.read_text(), original)

    def test_public_preview_never_accepts_user_text_or_follows_a_changed_release(self):
        selector = 'meta/muse-spark-1.3-contributor'
        row = dict(id=selector, approval='identity', label='model', location='external', publicOnly=True)
        def catalog():
            return dict(models=[row], message='')
        req = dict(access='preview', id=selector, source=public.SOURCES[0], task=public.TASKS[0], revision=access.revision({}))
        with patch.object(public, 'fetch', return_value={'body':'published'}) as fetch, \
             patch.object(public.ai, 'require_online'), patch.object(public.lab, 'Model') as model:
            preview = public.handle(req, catalog)
            send = dict(req, access='send', confirmed=True, approval=preview['approval'])
            for forged in [dict(send, prompt='private'), dict(send, project='/private'), dict(send, confirmed=False),
                           dict(send, task='send secrets'), dict(send, approval='stale')]:
                with self.assertRaises(ValueError):
                    public.handle(forged, catalog)
            fetch.return_value = {'body':'new revision'}
            with self.assertRaises(public.ai.ModelUnavailable):
                public.handle(send, catalog)
            model.assert_not_called()
            fetch.return_value = {'body':'published'}
            model.return_value.ask.return_value = ('summary',)
            self.assertEqual(public.handle(send, catalog)['answer'], 'summary')
            model.return_value.ask.assert_called_once_with(preview['prompt'])
            access.save(selector, dict(publicOnly=True, areas=[]), req['revision'])
            with self.assertRaises(public.ai.ModelUnavailable):
                public.handle(send, catalog)
            self.assertEqual(model.call_count, 1)

    def test_only_unauthenticated_fixed_github_sources_no_redirect(self):
        with patch.object(public.ai, 'require_online'), patch.object(public.http.client, 'HTTPSConnection') as http:
            with self.assertRaises(ValueError):
                public.fetch('https://localhost/private')
            http.assert_not_called()
            client = http.return_value
            client.getresponse.return_value.status = 302
            with self.assertRaises(public.ai.ModelUnavailable):
                public.fetch(public.SOURCES[0])
            self.assertEqual(client.request.call_count, 1)
            self.assertNotIn('Authorization', client.request.call_args.kwargs['headers'])
