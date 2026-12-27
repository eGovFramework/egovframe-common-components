import json
from pathlib import Path
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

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

    def test_search_rejects_invalid_questions_before_reading_documents(self):
        with patch.object(d.knowledge,'markdown_files',side_effect=AssertionError):
            for query in (None,23,False,[],{},'   ','x'*161):
                with self.subTest(query=query), self.assertRaisesRegex(ValueError,'검색어'):
                    self.call('search',question=query)
            with self.assertRaisesRegex(ValueError,'검색어'):
                self.call('search')
        self.assertIn('README.md:2',self.call('search',question='로그인')['text'])

    def test_search_matches_both_korean_forms_and_quotes_the_original(self):
        word = '한글검색어'
        decomposed = unicodedata.normalize('NFD',word)
        secret = unicodedata.normalize('NFD','비밀번호')
        for source,query in ((word,decomposed),(decomposed,word)):
            with self.subTest(source=source):
                self.readme.write_text(f'# 소개\n{source} 원문\n{secret}={source}\n`{source}`\n')
                self.assertEqual(self.call('search',question=query)['text'],f'README.md:2 · {source} 원문')
                self.assertEqual(self.call('search',question='다른검색어')['text'],'검색 결과 없음')

    def test_search_and_ai_excerpts_hide_korean_credentials(self):
        with patch.object(d.knowledge,'brain',return_value={'brain':'mini','model':'base'}):
            for form in ('NFC','NFD'):
                with self.subTest(form=form):
                    private = unicodedata.normalize(form,'REQ-611 인증키=EXAMPLE_ALPHA\nREQ-612 암호: EXAMPLE_GAMMA')
                    self.readme.write_text('EXAMPLE 공개\n'+private)
                    self.assertEqual(self.call('search',question='EXAMPLE')['text'],'README.md:1 · EXAMPLE 공개')
                    prompt = self.call('ai',mode='질의',question='EXAMPLE')['text']
                    self.assertIn('README.md:1 · EXAMPLE 공개',prompt)
                    self.assertNotIn('EXAMPLE_ALPHA',prompt)
                    self.assertNotIn('EXAMPLE_GAMMA',prompt)
                    for title in private.splitlines():
                        with self.assertRaisesRegex(ValueError,'ADR 제목'):
                            self.call('adr',version='missing',title=title)
                        with self.assertRaisesRegex(ValueError,'기밀'):
                            self.call('ai',mode='질의',question='EXAMPLE '+title)
                        self.readme.write_text(title)
                        with self.assertRaisesRegex(ValueError,'기밀'):
                            self.call('ai',mode='검토',path='README.md')
                        self.readme.write_text('EXAMPLE 공개')

    def test_decomposed_requirements_keep_original_quotes_without_sensitive_titles(self):
        quote = unicodedata.normalize('NFD','REQ-124를 검토')
        secret = unicodedata.normalize('NFD','비밀번호')
        mixed = '비'+unicodedata.normalize('NFD','밀번')+'호'
        source = f'{quote}\nREQ-125 비밀번호 SAMPLEA\nREQ-126 {secret} SAMPLEB\nREQ-127 {mixed} SAMPLEC\n'
        self.readme.write_text(source)
        self.assertEqual(self.call('search',question='검토')['text'],'README.md:1 · '+quote)
        self.assertEqual(self.call('search',question='SAMPLE')['text'],'검색 결과 없음')
        keys = ['requirements','trace']
        docs = self.call('preview',keys=keys)['docs']
        args = dict(docs=docs,version='missing',state='검토 필요')
        comparison = self.call('diff',**args)
        self.call('save',approval=comparison['approval'],**args)
        exported = self.call('export',keys=keys)['docs']
        saved = [(self.project/doc['path']).read_text() for doc in docs]
        for text in (str(docs),comparison['text'],str(exported),*saved):
            self.assertNotIn('SAMPLE',text)
            for number in (124,125,126,127):
                self.assertIn(f'REQ-{number}',text)
        self.assertIn('REQ-124 '+unicodedata.normalize('NFD','검토')+' · README.md:1',exported[0]['body'])
        with patch.object(d.knowledge,'ROOT',self.root/'out'):
            folder = Path(d.knowledge.export(self.project))
        for name in ('01 요구사항 정의서','02 요구사항 추적표'):
            text = (folder/(name+'.md')).read_text()
            self.assertIn('REQ-124',text)
            self.assertIn('README.md:1',text)
            self.assertNotIn('REQ-126',text)
            self.assertNotIn('REQ-127',text)
        self.assertIn('요구사항 인용 1건',(folder/'10 인수인계 및 완료 보고서.md').read_text())
        self.assertEqual(self.readme.read_text(),source)

    def test_adr_rejects_sensitive_titles_before_creating_directories(self):
        for title in ('비밀번호 SAMPLEA',unicodedata.normalize('NFD','비밀번호 SAMPLEB'),
                      '비'+unicodedata.normalize('NFD','밀')+'키 SAMPLEC'):
            with self.subTest(title=title), self.assertRaisesRegex(ValueError,'ADR 제목'):
                self.call('adr',version='missing',title=title)
        self.assertFalse((self.project/'docs').exists())

    def test_keys_must_be_a_nonempty_list_of_distinct_catalog_names(self):
        for action in ('preview','export'):
            for keys in ({'readme':False},'readme',None,[],[['readme']],['readme','readme'],['unknown']):
                with self.subTest(action=action,keys=keys), self.assertRaisesRegex(ValueError,'산출물'):
                    self.call(action,keys=keys)
        self.assertFalse((self.project/'.maru').exists())

    def test_init_requires_boolean_choices_before_creating_anything(self):
        for key in ('settings','structure'):
            for value in ('false',1,None):
                options = dict(structure=True,settings=True)
                options[key] = value
                with self.subTest(**options), self.assertRaises(ValueError):
                    self.call('init',version='missing',**options)
                self.assertEqual(set(self.project.iterdir()),{self.readme})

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

    def test_diff_separates_unterminated_lines_and_saves_exact_bytes(self):
        marker = '\\ 마지막 줄에 줄바꿈 없음'
        self.readme.write_text('기존 한글')
        for body,expected in [
            ('수정 한글',['-기존 한글',marker,'+수정 한글',marker]),
            ('수정 한글\n',['-수정 한글',marker,'+수정 한글']),
            ('수정 한글',['-수정 한글','+수정 한글',marker]),
        ]:
            with self.subTest(body=body,expected=expected):
                docs = self.call('read',path='README.md')['docs']
                docs[0]['body'] = body
                args = dict(docs=docs,version=self.call('list')['version'],state='작성 중')
                preview = self.call('diff',**args)
                self.assertEqual(preview['text'].splitlines()[3:],expected)
                self.call('save',approval=preview['approval'],**args)
                self.assertEqual(self.readme.read_bytes(),body.encode())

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

    def approved(self,*keys):
        args = dict(docs=self.call('preview',keys=list(keys))['docs'],
                    version=self.call('list')['version'],state='작성 중')
        args['approval'] = self.call('diff',**args)['approval']
        return args

    def test_comparison_binds_external_evidence_without_overwriting_manual_edits(self):
        source = self.project/'docs/spec.markdown'
        source.parent.mkdir()
        source.write_text('REQ-451 기존 조건\n')

        def compare():
            drafts = self.call('preview',keys=['requirements','trace'])['docs']
            # A plain Markdown edit may arrive without preview metadata.
            docs = [{k:doc[k] for k in ('path','body','version')} for doc in drafts]
            docs[0]['body'] += '\n담당자 확인\n'
            request = dict(docs=docs,version='missing',state='작성 중')
            request['approval'] = self.call('diff',**request)['approval']
            return request

        args = compare()
        self.assertIn('REQ-451',args['docs'][0]['body'])
        source.write_text('REQ-452 변경 조건\n')
        with self.assertRaisesRegex(ValueError,'근거'):
            self.call('save',**args)
        self.assertFalse((self.project/d.CONFIG).exists())
        for doc in args['docs']:
            self.assertFalse((self.project/doc['path']).exists())
        fresh = compare()
        (self.project/'schema.sql').write_text('CREATE TABLE example (id int);')
        self.call('save',**fresh)
        saved = (self.project/fresh['docs'][0]['path']).read_text()
        self.assertIn('담당자 확인',saved)
        self.assertIn('REQ-452',saved)
        self.assertNotIn('REQ-451',saved)

    def test_recomparison_shows_changed_trace_separately_from_edited_text(self):
        source = self.project/'test_demo.py'
        source.write_text('# REQ-991\n')
        doc = self.call('preview',keys=['trace'])['docs'][0]
        doc['body'] = doc['body'].replace('REQ-991','담당자 확인 중')+'\n수동 메모\n'
        args = dict(docs=[doc],version='missing',state='완료')
        first = self.call('diff',**args)
        source.write_text('# REQ-992\n')
        with self.assertRaisesRegex(ValueError,'근거'):
            self.call('save',approval=first['approval'],**args)
        again = self.call('diff',**args)
        comparison,changes = again['text'].split('저장할 본문 변경 사항')
        self.assertIn('-- REQ-991',comparison)
        self.assertIn('+- REQ-992',comparison)
        self.assertIn('test_demo.py:1',comparison)
        self.assertIn('담당자 확인 중',changes)
        self.assertNotIn('REQ-992',changes)
        self.assertFalse((self.project/doc['path']).exists())
        self.call('save',approval=again['approval'],**args)
        self.assertEqual((self.project/doc['path']).read_text(),doc['body'])

    def test_recomparison_without_preview_metadata_shows_removed_evidence(self):
        source = self.project/'test_demo.py'
        source.write_text('# REQ-991\n')
        preview = self.call('preview',keys=['trace'])['docs'][0]
        doc = {k:preview[k] for k in ('path','body','version')}
        args = dict(docs=[doc],version='missing',state='완료')
        first = self.call('diff',**args)
        source.unlink()
        again = self.call('diff',**args)
        self.assertNotEqual(first['text'],again['text'])
        self.assertIn('-- REQ-991',again['text'])
        self.assertIn('(현재 수집 근거)',again['text'])
        with self.assertRaisesRegex(ValueError,'근거'):
            self.call('save',approval=first['approval'],**args)
        self.assertFalse((self.project/d.CONFIG).exists())

    def test_unclosed_block_cannot_swallow_a_draft_or_bypass_approval(self):
        trace = self.project/'docs/requirements/trace.md'
        trace.parent.mkdir(parents=True)
        source = self.project/'test_case.py'
        source.write_text('# REQ-991\n')
        for opening in ('<!-- 설명','<pre>','<pre\n class="demo">','<SCRIPT>','<textarea>','<style>','~~~','```markdown'):
            original = '# 수동 기록\r\n\r\n'+opening+'\r\n예시\r\n'
            trace.write_bytes(original.encode())
            with self.subTest(opening=opening), self.assertRaisesRegex(ValueError,'자동 작성 구간'):
                self.call('preview',keys=['trace'])
            self.assertEqual(trace.read_bytes(),original.encode())

        # A draft already open in the editor may still contain hidden markers.
        doc = self.call('read',path='docs/requirements/trace.md')['docs'][0]
        doc['body'] += '\n<!-- maru:trace -->\n- REQ-991 시험\n<!-- /maru:trace -->\n'
        args = dict(docs=[doc],version='missing',state='검토 필요')
        approval = self.call('diff',**args)['approval']
        source.write_text('# REQ-992\n')
        with self.assertRaisesRegex(ValueError,'근거'):
            self.call('save',approval=approval,**args)
        self.assertEqual(trace.read_bytes(),original.encode())
        self.assertFalse((self.project/d.CONFIG).exists())

        repaired = original+'```\r\n'
        trace.write_bytes(repaired.encode())
        self.call('save',**self.approved('trace'))
        refreshed = self.call('preview',keys=['trace'])['docs'][0]['body']
        self.assertTrue(refreshed.startswith(repaired))
        self.assertEqual(refreshed.count('<!-- maru:trace -->'),1)
        self.assertIn('REQ-992',refreshed)
        self.assertNotIn('REQ-991',refreshed)

    def test_html_marker_examples_survive_preview_and_save(self):
        example = '<!-- maru:readme -->\n- REQ-991 예시\n<!-- /maru:readme -->\n'
        original = '# 소개\n\n'+''.join(opening+'\n'+example+closing+'\n'
                                    for opening,closing in [('<script>','</script>'),('<textarea>','</textarea>'),
                                                            ('<pre\n class="demo">','</pre>')])
        self.readme.write_text(original)
        args = self.approved('readme')
        self.call('save',**args)
        saved = self.readme.read_text()
        self.assertTrue(saved.startswith(original))
        self.assertIn('소개 · README.md:1',saved[len(original):])
        self.assertEqual(self.call('preview',keys=['readme'])['docs'][0]['body'],saved)

    def test_bom_does_not_hide_the_first_generated_marker(self):
        path = self.project/'docs/requirements/requirements.md'
        path.parent.mkdir(parents=True)
        path.write_text('\ufeff<!-- maru:requirements -->\nREQ-671 생성\n<!-- /maru:requirements -->\nREQ-672 직접 작성\n')
        args = self.approved('requirements')
        body = args['docs'][0]['body']
        self.assertTrue(body.startswith('\ufeff<!-- maru:requirements -->'))
        self.assertTrue(body.endswith('REQ-672 직접 작성\n'))
        self.assertEqual(body.count('<!-- maru:requirements -->'),1)
        evidence = d.knowledge.evidence(self.project)
        for text in (body,self.call('search',question='REQ')['text'],
                     '\n'.join(evidence['01 요구사항 정의서']),'\n'.join(evidence['02 요구사항 추적표'])):
            self.assertNotIn('REQ-671',text)
            self.assertIn('requirements.md:4',text)
        self.call('save',**args)
        self.assertEqual(path.read_bytes(),body.encode())

    def test_saved_trace_does_not_turn_test_only_ids_into_definitions(self):
        (self.project/'test_demo.py').write_text('# REQ-917\n')
        args = self.approved('requirements','trace')
        self.assertIn('REQ-917 · 정의 근거 미확인',args['docs'][1]['body'])
        self.call('save',**args)
        self.assertEqual(self.call('search',question='REQ')['text'],'README.md:2 · REQ-12 로그인')
        self.assertEqual(d.knowledge.evidence(self.project)['01 요구사항 정의서'],['REQ-12 · README.md:2'])
        self.assertNotIn('REQ-917',self.call('preview',keys=['requirements'])['docs'][0]['body'])

    def test_only_real_readme_markers_are_replaced_and_review_is_not_requoted(self):
        example = ('# 소개\r\n\r\n```markdown\r\n<!-- maru:readme -->\r\n예시 본문\r\n'
                   '<!-- /maru:readme -->\r\n```\r\n\r\nREQ-12 로그인\r\n')
        self.readme.write_bytes(example.encode())
        args = self.approved('readme')
        first = args['docs'][0]['body']
        self.assertTrue(first.startswith(example))
        self.assertIn('소개 · README.md:1',first)
        self.call('save',**args)
        refreshed = self.call('preview',keys=['readme'])['docs'][0]['body']
        self.assertEqual(refreshed,first)
        self.assertEqual(self.call('search',question='수동 확인 항목')['text'],'검색 결과 없음')
        self.readme.write_bytes((first+'<!-- maru:readme -->\n').encode())
        with self.assertRaisesRegex(ValueError,'자동 작성 구간'):
            self.call('preview',keys=['readme'])

    def test_settings_parent_file_does_not_consume_readme_approval(self):
        conflict = self.project/'.maru'
        conflict.write_text('기존 파일')
        original = self.readme.read_bytes()
        args = self.approved('readme')
        with self.assertRaises((OSError,ValueError)):
            self.call('save',**args)
        self.assertEqual(self.readme.read_bytes(),original)
        self.assertEqual(conflict.read_text(),'기존 파일')
        self.assertEqual(self.call('list')['version'],'missing')
        conflict.unlink()
        self.call('save',**args)
        self.assertEqual(self.readme.read_text(),args['docs'][0]['body'])
        self.assertEqual(self.call('list')['rows'][0]['state'],'작성 중')

    def test_docs_parent_file_rejects_entire_batch_until_removed(self):
        conflict = self.project/'docs'
        conflict.write_text('기존 파일')
        original = self.readme.read_bytes()
        args = self.approved('readme','requirements')
        with self.assertRaises((OSError,ValueError)):
            self.call('save',**args)
        self.assertEqual(self.readme.read_bytes(),original)
        self.assertEqual(conflict.read_text(),'기존 파일')
        self.assertFalse((self.project/'.maru').exists())
        conflict.unlink()
        self.call('save',**args)
        for doc in args['docs']:
            self.assertEqual((self.project/doc['path']).read_text(),doc['body'])
        self.assertEqual({r['id'] for r in self.call('list')['rows'] if r['state']=='작성 중'},
                         {'readme','requirements'})

    def test_late_config_collision_restores_original_and_removes_new_document(self):
        self.readme.chmod(0o640)
        original,info = self.readme.read_bytes(),self.readme.stat()
        args = self.approved('readme','requirements')
        config = self.project/d.CONFIG
        rename = d._rename

        def race(fd,src,dst,swap):
            if dst==config.name:
                for doc in args['docs']:
                    self.assertEqual((self.project/doc['path']).read_text(),doc['body'])
                config.write_text('외부 설정')
            rename(fd,src,dst,swap)

        with patch.object(d,'_rename',race),self.assertRaises(FileExistsError):
            self.call('save',**args)
        self.assertEqual(config.read_text(),'외부 설정')
        self.assertEqual(self.readme.read_bytes(),original)
        self.assertEqual(self.readme.stat().st_ino,info.st_ino)
        self.assertEqual(self.readme.stat().st_mode,info.st_mode)
        self.assertEqual(set(self.project.rglob('*')),{self.readme,config.parent,config})
        config.unlink()
        self.call('save',**args)
        self.assertEqual(self.readme.stat().st_mode,info.st_mode)
        self.assertEqual(config.stat().st_mode & 0o777,0o600)
        self.assertEqual((self.project/args['docs'][1]['path']).stat().st_mode & 0o777,0o600)

    def test_post_publish_conflict_restores_settings_but_keeps_other_writer(self):
        self.call('level',key='readme',level='권장',version='missing')
        config = self.project/d.CONFIG
        original = self.readme.read_bytes(),config.read_bytes()
        args = self.approved('readme','requirements')
        created = self.project/args['docs'][1]['path']
        rename = d._rename

        def edit(fd,src,dst,swap):
            rename(fd,src,dst,swap)
            if dst==config.name:
                created.write_text('외부 수정')

        with patch.object(d,'_rename',edit),self.assertRaises(ValueError):
            self.call('save',**args)
        self.assertEqual(created.read_text(),'외부 수정')
        self.assertEqual((self.readme.read_bytes(),config.read_bytes()),original)
        self.assertEqual(self.call('list')['version'],args['version'])
        self.assertEqual(list(self.project.rglob('.maru-*')),[])

    def test_review_only_rechecks_unchanged_document_after_staging(self):
        docs = self.call('read',path='README.md')['docs']
        args = dict(docs=docs,version='missing',state='완료')
        token = self.call('diff',**args)['approval']
        with patch.object(d.os,'fsync',side_effect=lambda fd:self.readme.write_text('외부 수정')), \
                self.assertRaises(ValueError):
            self.call('save',approval=token,**args)
        self.assertEqual(self.readme.read_text(),'외부 수정')
        self.assertFalse((self.project/'.maru').exists())

    def test_parent_redirect_while_staging_cannot_publish_or_clean_outside(self):
        original = self.readme.read_bytes()
        args = self.approved('readme','requirements')
        docs = self.project/'docs'
        docs.mkdir()
        outside = self.root/'outside'
        outside.mkdir()
        moved = self.project/'moved'
        sync = d.os.fsync

        def redirect(fd):
            sync(fd)
            if not moved.exists():
                docs.rename(moved)
                docs.symlink_to(outside)

        with patch.object(d.os,'fsync',redirect),self.assertRaises((ValueError,OSError)):
            self.call('save',**args)
        self.assertEqual(self.readme.read_bytes(),original)
        self.assertEqual(list(outside.iterdir()),[])
        self.assertEqual(list(moved.iterdir()),[])
        self.assertFalse((self.project/'.maru').exists())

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

    def test_invalid_title_and_body_are_rejected_before_writing(self):
        readme = self.call('read',path='README.md')['docs'][0]
        for value in (None,False,12,[],{}):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError,'ADR 제목'):
                    self.call('adr',version='missing',title=value)
                for action in ('diff','save'):
                    with self.assertRaisesRegex(ValueError,'문서 본문'):
                        self.call(action,version='missing',docs=[dict(readme,body=value)],state='작성 중')
        self.assertFalse((self.project/'docs').exists())
        self.assertEqual(self.readme.read_text(),readme['body'])
        diff = self.call('diff',version='missing',docs=[dict(readme,body='수정한 본문')],state='작성 중')
        self.assertIn('+수정한 본문',diff['text'])

    def test_lazy_quote_and_list_code_in_markdown_retain_real_citations(self):
        path = self.project/'docs/spec.markdown'
        path.parent.mkdir()
        self.readme.write_text('# 소개')
        for opening,continuation in [('> ','> '),('- ','  '),('> 1. ','>    ')]:
            with self.subTest(container=opening):
                path.write_text(opening+'설명 `예시\nREQ-801 <!-- 가짜\n'+continuation+'끝` REQ-301 본문\n\nREQ-302 본문')
                previews = self.call('preview',keys=['requirements','trace'])['docs']
                search = self.call('search',question='REQ')['text']
                for text in (previews[0]['body'],previews[1]['body'],search):
                    self.assertNotIn('REQ-801',text)
                    for number,line in [(301,3),(302,5)]:
                        self.assertIn(f'REQ-{number}',text)
                        self.assertIn(f'docs/spec.markdown:{line}',text)

    def test_lazy_ordered_text_and_standalone_comments_have_distinct_boundaries(self):
        self.readme.write_text('> 문단 `REQ-701 예시\n2. REQ-702 예시` REQ-703 실제\n\n'
                               '> 본문 `REQ-704 실제\n<!-- 설명 -->\nREQ-705 실제` REQ-706 실제\n')
        search = self.call('search',question='REQ')['text']
        previews = self.call('preview',keys=['requirements','trace'])['docs']
        expected = ((703,2),(704,4),(705,6),(706,6))
        for text in (search,previews[0]['body'],previews[1]['body']):
            self.assertNotIn('REQ-701',text)
            self.assertNotIn('REQ-702',text)
            for number,line in expected:
                self.assertIn(f'REQ-{number}',text)
                self.assertIn(f'README.md:{line}',text)
        self.assertEqual(d.knowledge.evidence(self.project)['01 요구사항 정의서'],
                         [f'REQ-{n} · README.md:{i}' for n,i in expected])

    def test_markdown_containers_and_comments_keep_real_line_numbers(self):
        for case, body, line in [
            ('quote', '> ```\n> REQ-21 예시\n> ```\nREQ-22 실제', 4),
            ('quote ends', '> ~~~\n> REQ-21 예시\nREQ-22 실제', 3),
            ('list', '- ```text\n  REQ-21 예시\n  ```\n\nREQ-22 실제', 5),
            ('list ends', '- 범위\n\n  ~~~\n  REQ-21 예시\nREQ-22 실제', 5),
            ('nested', '> 1. ```\n>    REQ-21 예시\n>    ```\n>    REQ-22 실제', 4),
            ('false close', '```\n    ```\nREQ-21 예시\n```\nREQ-22 실제', 5),
            ('indent', '    REQ-21 예시\n\tREQ-23 예시\nREQ-22 실제', 3),
            ('comment', '<!--\nREQ-21 예시\n--> REQ-22 실제 <!-- REQ-23 예시 -->', 3),
            ('list paragraph', '- 하나의 문단임\n      REQ-22 실제\n\n      REQ-21 예시', 2),
            ('inline HTML', 'a <code>REQ-21 예시</code>\n    REQ-22 실제\n\n    REQ-23 예시', 2),
            ('pre', '<PRE class="sample">\n```\nREQ-21 예시 <!--\n</PRE> REQ-22 실제', 4),
            ('split pre', '<pre\n class="demo">\nREQ-21 예시\n</pre> REQ-22 실제', 4),
            ('script', '<SCRIPT>\nREQ-21 예시\n</script> REQ-22 실제', 3),
            ('textarea', '앞 <textarea\n rows="2">\nREQ-21 예시\n</TEXTAREA> REQ-22 실제', 4),
            ('style', '<style>\nREQ-21 예시\n</style> REQ-22 실제', 3),
            ('code', '앞 <code>\nREQ-21 예시\n</code> REQ-22 실제 `REQ-23 예시`', 3),
            ('inline comment marker', '`<!--` 표기\n다음 문단\nREQ-22 실제', 3),
            ('escaped comment marker', '\\<!-- 표기\n다음 문단\nREQ-22 실제', 3),
            ('multiline span', 'x `REQ-21 예시\n<!-- REQ-23 예시 -->` REQ-22 실제', 2),
        ]:
            with self.subTest(case=case):
                self.readme.write_text(body+'\n')
                previews = self.call('preview',keys=['requirements','trace'])['docs']
                search = self.call('search',question='REQ')['text']
                evidence = d.knowledge.evidence(self.project)
                for text in (previews[0]['body'], previews[1]['body'], search,
                             *evidence['01 요구사항 정의서'], *evidence['02 요구사항 추적표']):
                    self.assertIn('REQ-22',text)
                    self.assertIn(f'README.md:{line}',text)
                    self.assertNotIn('REQ-21',text)
                    self.assertNotIn('REQ-23',text)
                self.assertEqual(evidence['01 요구사항 정의서'], [f'REQ-22 · README.md:{line}'])
                self.assertEqual(self.call('search',question='예시')['text'], '검색 결과 없음')

    def test_fenced_examples_are_not_evidence_or_search_results(self):
        self.readme.write_text('REQ-12 시작\n````md\n```\nREQ-99 예제\n~~~\n````\n'
                               'SFR-22 실제\n~~~text\nNFR-23 예제\n~~~~\nFUN-24 실제\n')
        with tempfile.TemporaryDirectory() as tmp, patch.object(d.knowledge,'ROOT',Path(tmp)):
            folder = Path(d.knowledge.export(self.project))
            definition = (folder/'01 요구사항 정의서.md').read_text()
            trace = (folder/'02 요구사항 추적표.md').read_text()
        preview = self.call('preview',keys=['requirements'])['docs'][0]['body']
        for text in (definition,trace,preview):
            for number,line in [('REQ-12',1),('SFR-22',7),('FUN-24',11)]:
                self.assertIn(number,text)
                self.assertIn(f'README.md:{line}',text)
            for example in ('REQ-99','NFR-23'):
                self.assertNotIn(example,text)
        self.assertEqual(self.call('search',question='예제')['text'],'검색 결과 없음')
        self.assertIn('README.md:11',self.call('search',question='실제')['text'])

    def test_adr_indexes_are_editable_but_not_decision_evidence(self):
        folder = self.project/'docs/adr'
        folder.mkdir(parents=True)
        (folder/'001.md').write_text('# 저장소 선택\nREQ-801 결정 근거\n')
        korean = '기술 결정 기록.md'
        for name in ('README.md','README.markdown','index.md','index.MARKDOWN','decisions.md',
                     'Decisions.markdown','adr.md',korean,unicodedata.normalize('NFD',korean)):
            with self.subTest(name=name):
                path = folder/name
                path.write_text('# 수동 목차\nREQ-800 참조 대장\n')
                drafts = self.call('preview',keys=['requirements','trace','adr'])['docs']
                doc = drafts[-1]
                self.assertEqual(doc['path'],'docs/adr/'+name)
                self.assertTrue(doc['body'].startswith('# 수동 목차\nREQ-800 참조 대장\n'))
                self.assertNotIn(doc['path'],doc['body'])
                self.assertNotIn('수동 목차',doc['evidence'])
                self.assertIn('저장소 선택 · docs/adr/001.md:1',doc['body'])
                evidence = d.knowledge.evidence(self.project)
                changes = evidence['08 변경 관리 대장']
                self.assertNotIn(doc['path'],changes)
                self.assertIn('docs/adr/001.md',changes)
                for text in (drafts[0]['body'],drafts[1]['body'],'\n'.join(evidence['01 요구사항 정의서']),
                             '\n'.join(evidence['02 요구사항 추적표'])):
                    self.assertNotIn('REQ-800',text)
                    self.assertIn('REQ-801',text)
                    self.assertIn('docs/adr/001.md:2',text)
                path.unlink()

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
            with self.assertRaisesRegex(ValueError,'검색어'):
                self.call('ai',mode='질의',question=None)
            preview = self.call('ai',**args)
            self.assertIn('REQ-12 로그인',preview['text'])
            self.readme.write_text('원본 변경')
            with self.assertRaises(ValueError):
                self.call('ai',approval=preview['approval'],**args)
            for sensitive in ('password=1234',unicodedata.normalize('NFD','비밀번호 SAMPLEB')):
                self.readme.write_text(sensitive)
                with self.assertRaises(ValueError):
                    self.call('ai',**args)
            policy.return_value = ('si',{'valid':True})
            with self.assertRaises(ValueError):
                self.call('ai',mode='질의',question='로그인')
            infer.assert_not_called()


if __name__=='__main__':
    unittest.main()
