from pathlib import Path
import tempfile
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

    def test_secret_exclusion_and_separate_agent_records(self):
        p = self.first
        memory.status(p,'enable')
        memory.begin(p,'a','첫 번째')
        memory.begin(p,'b','두 번째')
        self.assertIsNone(memory.begin(p,'a','비밀번호를 확인해줘'))
        self.assertEqual([i['text'] for i in memory.status(p)['items']],['두 번째'])
