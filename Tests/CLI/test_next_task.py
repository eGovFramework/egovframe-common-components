import unittest
from unittest.mock import patch
from pathlib import Path
import subprocess
import next_task


class NextTaskTests(unittest.TestCase):
    def test_context_and_partial_input_without_model(self):
        with patch.object(Path,'is_file',return_value=False):
            self.assertIn('실패', next_task.suggest('테스트 결과는?', '테스트가 실패했습니다', '')[0])
            self.assertIn('병목', next_task.suggest('성능은?', '지연이 큽니다', '변경 전')[0])
            for prefix in ('/plan','@main','!run','일치하지 않는 요청'):
                self.assertEqual([],next_task.suggest('검사', '통과',prefix))
            self.assertEqual([],next_task.suggest('검사', '', ''))

    def test_at_most_four_distinct_candidates_from_one_model_call(self):
        reply = '오류 분석 후 화면을 수정했고 성능 테스트는 통과했습니다'
        with patch.object(Path,'is_file',return_value=True), patch.object(subprocess,'run') as run:
            run.return_value.stdout = '실패 원인과 재현 절차를 정리해줘.'
            choices = next_task.suggest('검사',reply,'')
        run.assert_called_once()
        self.assertEqual(len(choices),4)
        self.assertEqual(choices[0],'실패 원인과 재현 절차를 정리해줘.')
        self.assertEqual(len({text.rstrip('.') for text in choices}),4)

    def test_accept_only_continuation_and_bound_processing(self):
        with patch.object(Path,'is_file',return_value=True), patch.object(subprocess,'run') as run:
            run.return_value.stdout = '실패한 모듈을 알려줘'
            self.assertEqual(next_task.suggest('검사','실패','실패한'),['실패한 모듈을 알려줘'])
            for text in ('다른 문장', '실패한 코드를 배포해줘','실패한 명령\n!run'):
                run.return_value.stdout = text
                self.assertEqual(next_task.suggest('검사','실패','실패한'),[])
            run.return_value.stdout = '로그인 모듈의 테스트가 실패했습니다.'
            choices = next_task.suggest('결과는?',run.return_value.stdout,'')
            self.assertIn('재현',choices[0])
            self.assertNotIn(run.return_value.stdout,choices)
            run.side_effect = subprocess.TimeoutExpired('on-device',4)
            self.assertIn('실패', next_task.suggest('검사','실패','')[0])
