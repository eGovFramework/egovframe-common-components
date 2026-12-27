import json
import os
from pathlib import Path
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

import doc_evidence as docs


class Evidence(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.folder = self.base/'demo'
        self.folder.mkdir()
        state = patch.object(docs.ops,'ROOT',self.base/'state')
        state.start()
        self.addCleanup(state.stop)

    def put(self,name,value):
        path = self.folder/name
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text(value if isinstance(value,str) else json.dumps(value))
        return path

    def test_project(self):
        self.put('README.md','# 게시판\n## 설치\n## 사용법\nREQ-12 게시물 조회\n')
        self.put('AGENTS.md','# 개발 지침\n## 배포 절차')
        self.put('docs/adr/001.md','# 데이터 저장소 선택')
        self.put('App.java','@RestController\n@RequestMapping("/api")\nclass App {\n// REQ-12\n@GetMapping(path = "/posts/{id}")\n}')
        self.put('src/test/FooTest.kt','// REQ-12')
        self.put('db.sql','CREATE TABLE IF NOT EXISTS "public"."board"(id int)')
        self.put('schema.ddl',"CREATE TABLE users (\n  name varchar(32) DEFAULT 'topSecret'\n);")
        self.put('App.kt','@RequestMapping("/base")\nclass Sample {\n@RequestMapping(method=RequestMethod.PUT,\n value="item")\n}')
        self.put('api.yaml','openapi: 3.0.0\npaths:\n  /posts:\n    post:\n      responses: {}')
        self.put('swagger.json',{'swagger':'2.0','paths':{'/items':{'put':{},'parameters':[]}}})
        self.put('docker-compose.yml','services:\n  board:\n    environment:\n      KEY: topSecret\n  db:\n    image: postgres')
        self.put('pom.xml','<project xmlns="urn:test"><dependencies><dependency><groupId>x</groupId><artifactId>core</artifactId><version>1.0</version></dependency></dependencies></project>')
        self.put('build.gradle.kts','implementation("org.demo:db:2")')
        self.put('.github/issues.json',[{'number':12,'title':'게시물 조회','state':'OPEN'},{'number':13,'state':'closed','pull_request':{}}])
        self.put('.git/HEAD','ref: refs/heads/main\n')
        self.put('.git/logs/HEAD','0'*40+' '+'a'*40+' Dev <dev@example.com> 1700000000 +0900\tcommit: topSecret')
        self.put('.git/refs/tags/v1','b'*40)
        result = docs.collect(self.folder)
        for key,values in {'readme':['게시판'],'install':['README.md:2','x:core:1.0','org.demo:db:2'],
                           'requirements':['REQ-12 게시물 조회','GitHub Issue #12 open'],
                           'trace':['README.md:4','App.java:4','FooTest.kt:1'],
                           'architecture':['Spring RestController','서비스 board','서비스 db'],
                           'programs':['Java','Kotlin'],'api':['GET /api/posts/{id}','App.java:5','POST /posts','PUT /items'],
                           'tables':['public.board'],'operations':['AGENTS.md:2'],'user':['사용법'],
                           'changes':['aaaaaaaaaaaa','v1','main'],'handover':['개발 지침'],'adr':['데이터 저장소 선택']}.items():
            for value in values:
                self.assertIn(value,'\n'.join(result[key]))
        self.assertIn('users.name · varchar(32)',str(result['tables']))
        self.assertIn('PUT /base/item',str(result['api']))
        for value in ['topSecret','dev@example.com','Issue #13','서비스 environment']:
            self.assertNotIn(value,str(result))

    def test_korean_particles_preserve_requirement_ids_and_trace_boundaries(self):
        self.put('README.md','REQ-101을 확인\nSFR-103은 필수\nNFR-104가 변경됨\nFUN-105를 검증\n'
                 'REQ-511이다.\nREQ-512도 적용\nXREQ-1 REQ-12B REQ-14_ REQ-15은A REQ-16도구 REQ-1234567')
        self.put('src/App.py','# REQ-101은 구현됨\n# FUN-105가 적용됨\n')
        self.put('tests/test_app.py','# REQ-101을 시험\n# FUN-105도 시험\n')
        result = docs.collect(self.folder)
        ids = ['REQ-101','SFR-103','NFR-104','FUN-105','REQ-511','REQ-512']
        for key in ('requirements','trace'):
            self.assertEqual([row.split()[0] for row in result[key]],ids)
        self.assertEqual(result['requirements'][0],'REQ-101 확인 · README.md:1')
        self.assertIn('REQ-101 · 정의 README.md:1 · 소스 src/App.py:1 · 시험 tests/test_app.py:1',result['trace'])
        self.assertIn('FUN-105 · 정의 README.md:4 · 소스 src/App.py:2 · 시험 tests/test_app.py:2',result['trace'])

    def test_decomposed_particles_in_definitions_sources_and_tests(self):
        self.put('README.md',unicodedata.normalize('NFD','REQ-124를 검토\nREQ-125도구 REQ-126은A\n'))
        self.put('src/App.py','# REQ-124에'+unicodedata.normalize('NFD','서 처리'))
        self.put('tests/test_app.py',unicodedata.normalize('NFD','# REQ-124입니다.'))
        result = docs.collect(self.folder)
        self.assertEqual(result['requirements'],['REQ-124 '+unicodedata.normalize('NFD','검토')+' · README.md:1'])
        self.assertEqual(result['trace'],['REQ-124 · 정의 README.md:1 · 소스 src/App.py:1 · 시험 tests/test_app.py:1'])

    def test_html_examples_do_not_interrupt_real_markers_or_citations(self):
        self.put('README.md','설명 `REQ-10 실제\n<script>\n` REQ-11 예시\n</script>\n'
                 '<pre\n class="demo">\n<!-- maru:readme -->\nREQ-12 예시\n</pre>\n'
                 '<textarea>REQ-13 예시</textarea> REQ-14 실제\n<prefix>REQ-15 실제')
        self.assertEqual(docs.collect(self.folder)['requirements'],
                         ['REQ-10 실제 · README.md:1','REQ-14 실제 · README.md:10','REQ-15 실제 · README.md:11'])

    def test_indented_paragraph_continuations_are_not_examples(self):
        self.put('README.md', '실제 문단\n    REQ-35 조회\n\n    REQ-36 예시\n'
                 '# 제목\n    REQ-37 예시\n> 실제 문단\n>     REQ-38 등록\n'
                 '- 첫 항목\n-     REQ-39 예시')
        result = docs.collect(self.folder)
        self.assertEqual(result['requirements'], ['REQ-35 조회 · README.md:2', 'REQ-38 등록 · README.md:8'])
        self.assertEqual([row.split()[0] for row in result['trace']], ['REQ-35', 'REQ-38'])

    def test_lazy_code_span_stops_at_paragraph_and_item_boundaries(self):
        self.put('README.markdown', '# 안내\n> 시작 `REQ-31 본문\n\n끝` REQ-32 본문\n\n'
                 '- 시작 `REQ-33 본문\n- 끝` REQ-34 본문\n\n'
                 '> 1. 시작 `REQ-35 본문\n> 2. 끝` REQ-36 본문\n')
        self.put('AGENTS.MARKDOWN', '# 배포 절차')
        result = docs.collect(self.folder)
        self.assertEqual([row.split()[0] for row in result['requirements']],
                         ['REQ-31', 'REQ-32', 'REQ-33', 'REQ-34', 'REQ-35', 'REQ-36'])
        self.assertIn('안내 · README.markdown:1',result['readme'])
        self.assertIn('배포 절차 · AGENTS.MARKDOWN:1',result['operations'])

    def test_generated_template_does_not_hide_edited_review_answers(self):
        self.put('README.md','# README\n\n<!-- maru:readme -->\nREQ-99 생성\n<!-- /maru:readme -->\n\n'
                 '## 수동 확인 항목\n\n- REQ-42 검토 답변\n\n## 수동 확인 항목\n')
        result = docs.collect(self.folder)
        self.assertEqual(result['requirements'], ['REQ-42 검토 답변 · README.md:9'])
        self.assertEqual(result['readme'], ['프로젝트 안내 · README.md','수동 확인 항목 · README.md:11'])

    def test_only_matching_code_and_comment_delimiters_hide_prose(self):
        self.put('README.md', 'REQ-10 앞 `` `REQ-11` <!-- `` REQ-12 뒤\n'
                 '미완성 ` REQ-13\n\n\\\\<!-- REQ-14\nREQ-15 --> REQ-16\n'
                 '<pre>\n```\n</pre> REQ-17\nREQ-18')
        rows = docs.collect(self.folder)['requirements']
        self.assertEqual([(row.split()[0], row.split(':')[-1]) for row in rows],
                         [('REQ-10','1'), ('REQ-12','1'), ('REQ-13','2'),
                          ('REQ-16','5'), ('REQ-17','8'), ('REQ-18','9')])

    def test_generated_sections_do_not_feed_the_next_draft(self):
        self.put('README.md','# 원본 안내\n<!-- maru:readme -->\n# 생성 제목\nREQ-88 생성 내용\n<!-- /maru:readme -->\nREQ-15 원본 요구사항')
        self.put('docs/adr/index.md','# 결정 목록\nREQ-89 생성 내용')
        result = docs.collect(self.folder)
        self.assertIn('원본 안내',str(result['readme']))
        self.assertIn('REQ-15 원본 요구사항 · README.md:6',result['requirements'])
        self.assertEqual(result['adr'],['근거 미확인'])
        for value in ('생성 제목','REQ-88','REQ-89','docs/adr/index.md'):
            self.assertNotIn(value,str(result))

    def test_legacy_timestamp_is_not_a_general_phone_exception(self):
        stamp = '20261222-191805-123456'
        self.put(f'docs/adr/{stamp}.md','# 저장 방식 결정\n## 연락처 010-1234-5678')
        self.put('docs/adr/20261322-191805-123456.md','# 잘못된 날짜')
        self.put(f'docs/{stamp}.md','REQ-42 다른 경로')
        self.put(docs.ops.ROOT/'supply'/f'{stamp}.summary',dict(tool='gitleaks',date='2026-12-22',count=2,project=docs.ops.digest(str(self.folder))[:12]))
        result = docs.collect(self.folder)
        self.assertIn(f'저장 방식 결정 · docs/adr/{stamp}.md:1',result['adr'])
        self.assertIn(f'{stamp}.summary',str(result['security']))
        for value in ('010-1234-5678','20261322','REQ-42'):
            self.assertNotIn(value,str(result))

    def test_results_are_project_specific(self):
        self.put('target/failsafe-reports/TEST-OrderIT.xml','<testsuite tests="4" failures="2" errors="0" skipped="1"/>')
        self.put('build/test-results/test/TEST-Foo.xml','<testsuites><testsuite tests="12" failures="1"/></testsuites>')
        self.put('pytest-report.json',{'summary':{'total':8,'passed':7,'failed':1}})
        self.put('gitleaks.json',[{'RuleID':'abc','Secret':'neverprint'}])
        self.put('trivy.json',{'Results':[{'Vulnerabilities':[{'Severity':'CRITICAL','Title':'neverprint'},{'Severity':'LOW'}]}]})
        self.put(docs.ops.ROOT/'supply'/'corrupt.summary','['*1800+']'*1800)
        for name,project in [('ours',self.folder),('other',self.base)]:
            self.put(docs.ops.ROOT/'supply'/(name+'.summary'),dict(tool='trivy',date='2026-12-20',count=7,warning=True,project=docs.ops.digest(str(project))[:12]))
        result = docs.collect(self.folder)
        self.assertIn('failures 2',str(result['integration']))
        self.assertIn('tests 12',str(result['unit']))
        self.assertIn('passed 7',str(result['unit']))
        for value in ['Gitleaks 탐지 1건','Trivy 취약점 2건','HIGH 이상 1건','경고 있음','ours.summary']:
            self.assertIn(value,str(result['security']))
        self.assertNotIn('other.summary',str(result))
        self.assertNotIn('neverprint',str(result))

    def test_unsafe_and_missing_evidence(self):
        outside = self.put(self.base/'outside'/'trivy.json',{'Results':[]})
        (self.folder/'trivy.json').symlink_to(outside)
        (self.folder/'links').symlink_to(outside.parent)
        os.link(outside,self.folder/'trivy-hard.json')
        os.mkfifo(self.folder/'fifo.md')
        self.put('README.md','# password: neverprint\n# [bad](https://neverprint)\n# ghp_neverprint\n```\nREQ-10 neverprint\n```')
        self.put('issues.json',[{'number':1,'title':'api_key neverprint','state':'open'}])
        self.put('App.java','@GetMapping("/token/neverprint")')
        self.put('trivy-report.json',{'Results':[{'Vulnerabilities':'invalid'}]})
        self.put('TEST-x.xml','<!DOCTYPE testsuite [<!ENTITY x "1">]><testsuite tests="&x;"/>')
        self.put('pytest-report.json','['*2000)
        self.put('large.sql','create table neverprint(id int);'+' '*docs.MAX_FILE)
        result = docs.collect(self.folder)
        self.assertNotIn('neverprint',str(result))
        for key in ('security','unit','integration','api','tables'):
            self.assertIn('근거 미확인',result[key])
        self.assertIn('수집 한도',str(result['tables']))
        self.assertIn('근거 미확인',str(result['trace']))


if __name__=='__main__':
    unittest.main()
