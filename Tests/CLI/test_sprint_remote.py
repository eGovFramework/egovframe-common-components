import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

import sprint_remote as remote
import sprint_proposal as proposal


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
