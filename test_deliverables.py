import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parent))
import deliverables as d


class Documents(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.project = self.root/'personal/demo'
        self.project.mkdir(parents=True)
        self.readme = self.project/'README.md'
        self.readme.write_text('# 소개\nREQ-12 로그인\n')
        p = patch.object(d.portfolio,'project_root',return_value=self.root)
        p.start()
        self.addCleanup(p.stop)

    def call(self,action,**args):
        return d.run(self.project,action,args)

    def test_groups_and_optional_initialization(self):
        for group,required in [('personal',2),('si',14),('public',15)]:
            project = self.root/group/'app'
            project.mkdir(parents=True)
            rows = d.run(project,'list',{})['rows']
            self.assertEqual(sum(r['level']=='필수' for r in rows),required)
            self.assertEqual(rows[-1]['level'],'권장')
            self.assertFalse((project/'.maru').exists())
        self.call('init',structure=True,settings=False,version='missing')
        self.assertTrue((self.project/'docs/api').is_dir())
        self.assertFalse((self.project/'.maru').exists())
        self.call('level',key='tables',level='필수',version='missing')
        with self.assertRaises(ValueError):
            self.call('level',key='tables',level='선택',version='missing')
        self.assertEqual(next(r['level'] for r in self.call('list')['rows'] if r['id']=='tables'),'필수')

    def test_recognize_review_and_invalidate(self):
        existing = self.project/'docs/01 요구사항 정의서.md'
        existing.parent.mkdir()
        existing.write_text('수동 기록\n')
        docs = self.call('preview',keys=['requirements'])['docs']
        self.assertEqual(docs[0]['path'],'docs/01 요구사항 정의서.md')
        self.assertTrue(docs[0]['body'].startswith('수동 기록\n'))
        self.assertIn('REQ-12',docs[0]['body'])
        args = dict(docs=docs,version='missing',state='완료')
        preview = self.call('diff',**args)
        self.assertIn('+## 수집 근거',preview['text'])
        self.assertEqual(existing.read_text(),'수동 기록\n')
        self.call('save',approval=preview['approval'],**args)
        state = lambda: next(r['state'] for r in self.call('list')['rows'] if r['id']=='requirements')
        self.assertEqual(state(),'완료')
        existing.write_text(existing.read_text()+'사용자 추가\n')
        self.assertEqual(state(),'검토 필요')
        refreshed = self.call('preview',keys=['requirements'])['docs'][0]['body']
        self.assertTrue(refreshed.endswith('사용자 추가\n'))
        self.assertEqual(refreshed.count('## 수집 근거'),1)

    def test_stale_batch_or_modified_approval_never_overwrites(self):
        docs = self.call('preview',keys=['readme','install'])['docs']
        args = dict(docs=docs,version='missing',state='작성 중')
        token = self.call('diff',**args)['approval']
        docs[0]['body'] += '미승인 수정'
        with self.assertRaises(ValueError):
            self.call('save',approval=token,**args)
        dest = self.project/docs[1]['path']
        dest.parent.mkdir(parents=True)
        dest.write_text('새 파일')
        with self.assertRaises(ValueError):
            self.call('diff',**args)
        self.assertEqual(dest.read_text(),'새 파일')
        self.assertEqual(self.readme.read_text(),'# 소개\nREQ-12 로그인\n')

    def test_links_and_arbitrary_paths(self):
        (self.project/'docs').symlink_to(self.root)
        with self.assertRaises(ValueError):
            self.call('init',structure=True,settings=True,version='missing')
        with self.assertRaises(ValueError):
            self.call('read',path='../demo/README.md')
        (self.project/'.maru').symlink_to(self.root)
        with self.assertRaises(ValueError):
            self.call('level',key='readme',level='선택',version='missing')
        self.assertFalse((self.root/'deliverables.json').exists())

    def test_adr_and_export(self):
        result = self.call('adr',title='큐 도입',version='missing')
        self.assertIn('큐 도입',Path(result['text']).read_text())
        self.assertIn('큐 도입',self.call('preview',keys=['adr'])['docs'][0]['body'])
        self.assertEqual(self.call('export',keys=['readme'])['docs'][0]['body'],self.readme.read_text())

    def test_brain_preview_binds_policy_model_and_content(self):
        config = self.root/'fleet.json'
        config.write_text(json.dumps(dict(brain='mini',devices=[dict(id='mini',role='brain')],model='base')))
        args = dict(mode='검토',path='README.md')
        with patch.object(d.ax_fleet,'CONFIG',config), patch.object(d.ax_fleet,'infer') as infer, \
                patch.object(d.knowledge.network,'read_profile',return_value=('personal',{'valid':True})) as policy:
            preview = self.call('ai',**args)
            self.assertIn('REQ-12 로그인',preview['text'])
            self.readme.write_text('원본 변경')
            with self.assertRaises(ValueError):
                self.call('ai',approval=preview['approval'],**args)
            self.readme.write_text('password=1234')
            with self.assertRaises(ValueError):
                self.call('ai',**args)
            policy.return_value = ('si',{'valid':True})
            with self.assertRaises(ValueError):
                self.call('ai',mode='질의',question='로그인')
            infer.assert_not_called()


if __name__=='__main__':
    unittest.main()
