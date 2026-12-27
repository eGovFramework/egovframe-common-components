import hashlib
import os
from pathlib import Path
import tempfile
import unicodedata
import unittest
from unittest.mock import patch
import space_memory as memory


class Checkpoints(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name).resolve()
        self.first = home/'one'
        self.second = home/'two'
        self.first.mkdir()
        self.second.mkdir()
        state = patch.object(memory.w,'STATE',home/'state'/'packages')
        state.start()
        self.addCleanup(state.stop)

    def test_korean_spellings_share_memory_only_when_the_folder_is_the_same(self):
        composed = self.first/'기억'
        decomposed = Path(unicodedata.normalize('NFD',str(composed)))
        composed.mkdir()
        memory.status(composed,'enable')
        token = memory.begin(composed,'agent','중단된 검사')
        if not decomposed.exists():
            decomposed.mkdir()
        if composed.samefile(decomposed):
            self.assertEqual(memory.status(decomposed),memory.status(composed))
            self.assertEqual(memory.status(decomposed)['items'][0]['id'],token)
            memory.begin(decomposed,'agent','이어서 검사')
            self.assertEqual(memory.status(composed)['items'][0]['text'],'이어서 검사')
            memory.status(decomposed,'disable')
            self.assertFalse(memory.status(composed)['enabled'])
            memory.status(decomposed,'enable')
            self.assertEqual(memory.status(composed),dict(enabled=True,items=[]))
        else:
            self.assertFalse(memory.status(decomposed)['enabled'])
            memory.status(decomposed,'enable')
            memory.begin(decomposed,'agent','다른 폴더')
            self.assertEqual(memory.status(composed)['items'][0]['id'],token)
            memory.status(composed,'disable')
            self.assertEqual(memory.status(decomposed)['items'][0]['text'],'다른 폴더')

    def test_existing_memory_keys_work_from_either_spelling_and_clear_together(self):
        composed = self.first/'기억'
        decomposed = Path(unicodedata.normalize('NFD',str(composed)))
        composed.mkdir()
        if not decomposed.exists() or not composed.samefile(decomposed):
            self.skipTest('정규화를 구분하는 파일 시스템')
        directory = memory.w.STATE.parent/'space-memory'
        directory.mkdir(mode=0o700,parents=True)
        info = composed.stat()
        item = dict(id='old',agent='agent',text='기존 요청',at=1,state='pending')
        saved = dict(identity=[info.st_dev,info.st_ino],items={'agent':item},history={})
        keys = [directory/(hashlib.sha256(os.fsencode(path)).hexdigest()+'.json')
                for path in (composed,decomposed)]
        for key,alias in zip(keys,(decomposed,composed)):
            with self.subTest(alias=alias):
                memory.relay.store(key,saved)
                self.assertEqual(memory.status(alias),dict(enabled=True,items=[item]))
                self.assertEqual(memory._location(alias)[0],key)
                memory.begin(alias,'agent','이어서 작업')
                self.assertEqual(memory.status(composed)['items'][0]['text'],'이어서 작업')
                memory.status(decomposed,'disable')
                self.assertFalse(memory.status(composed)['enabled'])
        for key in keys:
            memory.relay.store(key,saved)
        memory.status(decomposed,'disable')
        self.assertFalse(memory.status(composed)['enabled'])
        self.assertFalse(any(key.exists() for key in keys))
        memory.relay.store(keys[1],saved)
        composed.rename(self.second/'이전 폴더')
        composed.mkdir()
        self.assertFalse(memory.status(composed)['enabled'])
        memory.status(composed,'enable')
        memory.status(decomposed,'disable')
        self.assertEqual(memory.relay.read(keys[1]),saved)

    def test_stale_mobile_delete_preserves_newly_received_checkpoint(self):
        path = self.first
        reviewed = memory.status(path,'enable')
        memory.begin(path,'agent','추가된 작업')

        def check(current):
            if current != reviewed:
                raise ValueError('현재 기록과 다릅니다.')

        with self.assertRaisesRegex(ValueError,'현재 기록'):
            memory.status(path,'disable',check=check)
        self.assertEqual(memory.status(path)['items'][0]['text'],'추가된 작업')

    def test_interruption_restart_disable_and_late_answer(self):
        p = self.first
        self.assertIsNone(memory.begin(p,'agent','작업'))
        self.assertFalse(memory._location(p)[0].exists())
        memory.status(p,'enable')
        token = memory.begin(p,'agent','중단된 검사')
        self.assertEqual(memory.status(p)['items'][0]['text'],'중단된 검사')
        memory.complete(p,'agent',token,dict(state='blocked',text='질문'))
        self.assertEqual(memory.status(p)['items'][0]['state'],'pending')
        self.assertFalse(memory.status(self.second)['enabled'])
        memory.status(p,'disable')
        memory.complete(p,'agent',token,dict(state='idle',text='뒤늦은 답변'))
        self.assertFalse(memory._location(p)[0].exists())

    def test_submitted_suggestion_learning_and_project_identity(self):
        self.set_predictions('on')
        p = self.first
        memory.status(p,'enable')
        token = memory.begin(p,'first','결과 확인')
        memory.complete(p,'first',token,dict(state='idle',text='실패: 내부 상세 데이터'))
        offered = ['실패 로그를 요약해줘','실패 범위를 알려줘','실패한 케이스를 정리해줘','실패 원인을 찾아줘']
        with patch.object(memory.next_task,'suggest',return_value=offered):
            self.assertEqual(memory.predict(p,'first','결과 확인','실패',''),offered)
        self.assertEqual(memory.status(p)['items'][0]['text'],offered[0])
        self.assertNotIn('내부 상세 데이터',memory._location(p)[0].read_text())
        learned = offered[2]
        memory.begin(p,'second',learned)
        with patch.object(memory.next_task,'suggest',return_value=offered):
            self.assertEqual(memory.predict(p,'third','다시 검사','오류가 발생했습니다','실패'),
                             [learned,offered[0],offered[1],offered[3]])
        p.rename(p.parent/'old')
        p.mkdir()
        self.assertFalse(memory.status(p)['enabled'])

    def set_predictions(self,value):
        import agent_hub
        with patch.object(agent_hub,'projects',return_value=({},'')):
            memory.permissions.command(['predictions',value])

    def test_revocation_during_suggestion_hides_offers_but_preserves_pending(self):
        self.set_predictions('on')
        p = self.first
        memory.status(p,'enable')
        token = memory.begin(p,'first','결과 확인')
        memory.complete(p,'first',token,dict(state='idle',text='실패'))
        memory.begin(p,'second','아직 진행 중')
        def revoke(*args):
            self.set_predictions('off')
            return ['추가 추천']
        with patch.object(memory.next_task,'suggest',side_effect=revoke):
            self.assertEqual(memory.predict(p,'first','결과 확인','실패',''),[])
        self.assertEqual([item['text'] for item in memory.status(p)['items']],['아직 진행 중'])

    def test_predictions_off_finishes_pending_without_new_recommendation(self):
        p = self.first
        memory.status(p,'enable')
        token = memory.begin(p,'agent','결과 확인')
        with patch.object(memory.next_task,'suggest',side_effect=AssertionError):
            self.assertEqual(memory.predict(p,'agent','결과 확인','실패',''),[])
            memory.complete(p,'agent',token,dict(state='idle',text='실패'))
        self.assertEqual(memory.status(p),dict(enabled=True,items=[]))

    @patch.object(memory.permissions,'predictions_enabled',new=lambda: True)
    def test_decomposed_secrets_excluded_from_new_and_legacy_memory(self):
        p = self.first
        memory.status(p,'enable')
        secret = unicodedata.normalize('NFD','비밀번호: 합성예시')
        mixed = '토'+unicodedata.normalize('NFD','큰')+'=예시'
        for text in (secret,mixed,unicodedata.normalize('NFD','토큰：합성예시')):
            self.assertIsNone(memory.begin(p,'a',text))
        safe = unicodedata.normalize('NFD','검사 계속')
        memory.begin(p,'a',safe)
        memory.begin(p,'b','이전 작업')
        file,_ = memory._location(p)
        data = memory.relay.read(file)
        data['items']['b']['text'] = secret
        data['items']['a']['choices'] = [mixed,safe]
        data['history'][memory._topic('실패')] = secret
        memory.relay.store(file,data)
        items = memory.status(p)['items']
        self.assertEqual([(i['text'],i['choices']) for i in items],[(safe,[safe])])
        cleaned = memory.relay.read(file)
        self.assertEqual(cleaned['items'],{'a':items[0]})
        self.assertEqual(cleaned['history'],{})
        self.assertNotIn(secret,file.read_text())
        self.assertNotIn(mixed,file.read_text())
        revision = file.stat().st_ino
        memory.status(p)
        self.assertEqual(file.stat().st_ino,revision)
        with patch.object(memory.next_task,'suggest',return_value=['다시 검사']):
            self.assertEqual(memory.predict(p,'a','검사','실패',''),['다시 검사'])

    @patch.object(memory.permissions,'predictions_enabled',new=lambda: True)
    def test_token_assignments_do_not_become_pending_or_learned_suggestions(self):
        p = self.first
        memory.status(p,'enable')
        safe = '토큰 사용량 확인'
        for secret in ('access_token=synthetic', 'Refresh-Token：synthetic', '"authToken": "synthetic"',
                       'TOKEN＝synthetic', '토'+unicodedata.normalize('NFD','큰')+'：synthetic'):
            with self.subTest(secret=secret):
                self.assertIsNone(memory.begin(p,'agent',secret))
        token = memory.begin(p,'agent',safe)
        memory.complete(p,'agent',token,dict(state='idle',text='실패'))
        file,_ = memory._location(p)
        data = memory.relay.read(file)
        data['history'][memory._topic('실패')] = 'access_token=synthetic'
        memory.relay.store(file,data)
        with patch.object(memory.next_task,'suggest',return_value=['token: synthetic',safe]):
            self.assertEqual(memory.predict(p,'agent','검사','실패',''),[safe])
        item, = memory.status(p)['items']
        self.assertEqual((item['text'],item['choices']), (safe,[safe]))
        self.assertNotIn('synthetic',file.read_text())

    @patch.object(memory.permissions,'predictions_enabled',new=lambda: True)
    def test_non_list_choices_never_become_characters_or_hide_saved_requests(self):
        memory.status(self.first,'enable')
        memory.begin(self.first,'agent','계속할 요청')
        file,_ = memory._location(self.first)
        saved = memory.relay.read(file)
        healthy = saved['items']['agent']
        other = dict(id='old',agent='other',state='pending',text='다른 요청',at=1)
        for choices in ('access_token=EXAMPLE',None):
            with self.subTest(choices=choices):
                items = dict(agent=healthy,other=dict(other,choices=choices))
                memory.relay.store(file,dict(saved,items=items))
                self.assertEqual(memory.status(self.first)['items'],[healthy,other])
                self.assertEqual(memory.relay.read(file)['items'],dict(agent=healthy,other=other))

    def test_unreadable_neighbors_do_not_hide_or_replace_healthy_memory_or_block_disable(self):
        other = dict(id='old',agent='other',state='pending',text='다른 요청')
        for broken in (None,{},dict(other,at='yesterday'),dict(other,at=True)):
            with self.subTest(broken=broken):
                memory.status(self.first,'enable')
                memory.begin(self.first,'agent','이어서 진행')
                file,_ = memory._location(self.first)
                data = memory.relay.read(file)
                healthy = data['items']['agent']
                data['items']['other'] = broken
                memory.relay.store(file,data)
                original = file.read_bytes()
                self.assertEqual(memory.status(self.first)['items'],[healthy])
                self.assertEqual(file.read_bytes(),original)
                memory.begin(self.first,'new','새 요청')
                saved = memory.relay.read(file)
                self.assertEqual(saved['items']['agent'],healthy)
                self.assertEqual(saved['items']['other'],broken)
                self.assertFalse(memory.status(self.first,'disable')['enabled'])
                self.assertFalse(file.exists())

    def legacy_history(self):
        memory.status(self.first,'enable')
        memory.begin(self.first,'a','유지할 작업')
        file,_ = memory._location(self.first)
        data = memory.relay.read(file)
        data['history'] = {'old':unicodedata.normalize('NFD','비밀번호: 합성예시'),'other':'유지할 추천'}
        memory.relay.store(file,data)
        return file

    def test_hidden_history_cleaned_even_with_predictions_off(self):
        file = self.legacy_history()
        with patch.object(memory.permissions,'predictions_enabled',return_value=False):
            self.assertEqual(memory.status(self.first)['items'][0]['text'],'유지할 작업')
        self.assertEqual(memory.relay.read(file)['history'],{'other':'유지할 추천'})

    def test_refused_operation_and_replaced_project_never_rewrite_legacy_data(self):
        file = self.legacy_history()
        original = file.read_bytes()
        def reject(view):
            raise ValueError('승인 철회')
        with self.assertRaisesRegex(ValueError,'승인 철회'):
            memory.status(self.first,'disable',check=reject)
        self.assertEqual(file.read_bytes(),original)
        self.first.rename(self.first.parent/'old')
        self.first.mkdir()
        self.assertFalse(memory.status(self.first)['enabled'])
        self.assertEqual(file.read_bytes(),original)

    def test_cleanup_does_not_replace_a_newer_checkpoint(self):
        file = self.legacy_history()
        replacement = memory.relay.read(file)
        replacement['history'].clear()
        replacement['items']['a']['text'] = '새로 도착한 작업'
        def replace(view):
            memory.relay.store(file,replacement)
        with self.assertRaisesRegex(ValueError,'변경'):
            memory.status(self.first,check=replace)
        self.assertEqual(memory.relay.read(file),replacement)

    def test_cleanup_cannot_rewrite_linked_or_read_only_records(self):
        file = self.legacy_history()
        original = file.read_bytes()
        file.chmod(0o400)
        with self.assertRaisesRegex(ValueError,'권한'):
            memory.status(self.first)
        self.assertEqual(file.read_bytes(),original)
        file.chmod(0o600)
        moved = file.rename(self.second/'checkpoint')
        file.symlink_to(moved)
        with self.assertRaisesRegex(ValueError,'권한'):
            memory.status(self.first,'enable')
        self.assertTrue(file.is_symlink())
        self.assertEqual(moved.read_bytes(),original)

    def test_secret_exclusion_and_separate_agent_records(self):
        p = self.first
        memory.status(p,'enable')
        memory.begin(p,'a','첫 번째')
        memory.begin(p,'b','두 번째')
        self.assertIsNone(memory.begin(p,'a','비밀번호를 확인해줘'))
        self.assertEqual([i['text'] for i in memory.status(p)['items']],['두 번째'])
