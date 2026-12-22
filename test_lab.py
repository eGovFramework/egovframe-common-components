from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import lab
import lab_search
import studio


class Lab(unittest.TestCase):
    def test_exact_quote_must_belong_to_numbered_source(self):
        sources = [('A','Power is down'),('B','System running')]
        self.assertTrue(lab.cited('[2] "System running"', sources))
        for bad in ('[2] "Power is down"', '[0] "System running"', '[1] "Power"',
                    '[1] "Power is down" [4] "invented"', 'No reference'):
            self.assertFalse(lab.cited(bad, sources))

    def test_changed_evidence_needs_new_approval(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()/'repo'
            (root/'.git').mkdir(parents=True)
            file = root/'README.md'
            def plan():
                page = studio.Page('tokens',root,'Ledger')
                page.request = 'solve-apple'
                lab.personal(page)
                return page
            file.write_text('Ledger: Friday')
            approval = plan().execute('solve-apple')
            self.assertIn('Friday',approval['message'])
            file.write_text('Ledger: Saturday')
            with self.assertRaisesRegex(ValueError,'상태 변경'):
                plan().execute('solve-apple',approval['token'])

    def test_no_secret_or_unrelated_document(self):
        with patch.object(lab_search,'PUBLIC',Path('/nonexistent/maru-public-tools')):
            for value in ('bad\nAuthorization: Bearer sensitive', 'nohits', '   ', 'x'*241):
                with self.assertRaises(ValueError):
                    lab_search.retrieve(None,value)

    def test_benchmark_rejects_parallel_and_redirected_writes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            with patch.object(lab,'REPORT',root/'lab/last.json'):
                with lab.session_lock():
                    with self.assertRaisesRegex(ValueError,'진행 중'), lab.session_lock():
                        self.fail('simultaneous runs')
                (root/'lab').rename(root/'other')
                (root/'lab').symlink_to(root/'other')
                with self.assertRaisesRegex(ValueError,'경로'), lab.session_lock():
                    self.fail('redirect')

    def test_recovery_is_separate_from_first_pass(self):
        cases = lab.lab_cases.CASES
        sources = {k:lab.lab_cases.evidence(c,2) for k,c in cases.items()}
        wrong = dict(ok=False,reason='invalid',ms=300,tokens=None)
        right = dict(ok=True,reason='correct',ms=120,tokens=64)
        scores = {key:dict(plain=wrong,guided=right) for key in cases}
        scores['debugging'] = dict(plain=right,guided=wrong,retry=right)
        report = dict(at='2026-01-01',suite=lab.suite_id(sources),rows={'apple':dict(model='local',scores=scores)})
        title,detail = lab.render(report,sources)[0]
        self.assertIn('5/5',title)
        self.assertIn('근거 추가  4/5',detail)
        self.assertIn('오답 재시도  1/1',detail)
        self.assertIn('토큰 미제공',detail)
        with self.assertRaises(ValueError):
            lab.render(report,{**sources,'debugging':[]})
