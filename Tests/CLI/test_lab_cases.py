import json
import unittest
from dataclasses import replace

from lab_cases import CASES, evidence


class LabCases(unittest.TestCase):
    def grade(self, slug, expected, **answer):
        ok, reason = CASES[slug].check(json.dumps(answer))
        self.assertIs(ok, expected, reason)
        self.assertRegex(reason, '[가-힣]')

    def test_csv_preserves_escaped_separator_and_inner_space(self):
        options = dict(delimiter='|', quotechar="'", escapechar='\\', skipinitialspace=True)
        self.grade('coding', True, **options)
        for key, value in [('delimiter', ','), ('escapechar', '/'), ('quotechar', '"'),
                           ('skipinitialspace', False), ('skipinitialspace', 1), ('delimiter', []),
                           ('escapechar', '\ud800'), ('quotechar', '')]:
            self.grade('coding', False, **{**options, key: value})

    def test_debugging_requires_exact_argv_not_keyword_presence(self):
        args = ['server', '--agent', 'omp']
        self.grade('debugging', True, args=args)
        for wrong in [args[:2], args + ['ctx_doctor'], ['server', '--agent', 'claude-code'],
                      ['server', '--host', 'omp'], ['server --agent omp'], ' '.join(args)]:
            self.grade('debugging', False, args=wrong)
        self.grade('debugging', False, args=args, command='ctx_doctor')
        valid = json.dumps({'args': args})
        for answer in ['{"args":[],' + valid[1:], valid + ' ' + valid, '수정: ' + valid]:
            self.assertFalse(CASES['debugging'].check(answer)[0])

    def test_sql_counts_nulls_and_preserves_tie_order(self):
        rows = [[1, 2, 1, 40], [3, 2, 2, 40], [2, 0, 0, 0], [4, 0, 0, 0]]
        self.grade('sql', True, rows=rows)
        for wrong in [rows[:2], [rows[1], rows[0]] + rows[2:], [[1, 2, 2, 40]] + rows[1:],
                      [[True, 2, 1, 40]] + rows[1:], 'SELECT 1', [None]]:
            self.grade('sql', False, rows=wrong)

    def test_schedule_rejects_greedy_overlap_and_invented_total(self):
        self.grade('algorithm', True, jobs=list('BEFH'), total=25)
        for jobs, total in [('ACEFH', 24), ('ADG', 23), ('BD', 25), ('BB', 24), ('BEFH', 24),
                            ('BEFH', 25.0), ('BHEF', 25), ('BX', 25), ([{}], 25)]:
            self.grade('algorithm', False, jobs=list(jobs), total=total)

    def test_acl_rejects_broad_grants_and_wrong_diagnosis(self):
        blocked = ['10.42.0.19', '10.42.0.28']
        self.grade('incident', True, blocked=blocked, allow='10.42.0.16/28')
        for cidr in ['10.42.0.0/27', '0.0.0.0/0', '10.42.0.19/28', '10.42.0.16/29']:
            self.grade('incident', False, blocked=blocked, allow=cidr)
        self.grade('incident', False, blocked=blocked + ['10.42.0.9'], allow='10.42.0.16/28')

    def test_malformed_or_nested_answers_fail_cleanly(self):
        for case in CASES.values():
            for answer in ['', 'null', '[]', '{', '{}', '{"x":' + '[' * 1500 + ']' * 1500 + '}',
                           'x' * 4097, '\ud800', '{"jobs":[{}],"total":1}']:
                ok, reason = case.check(answer)
                self.assertIs(ok, False)
                self.assertRegex(reason, '[가-힣]')

    def test_retry_adds_complementary_domain_evidence(self):
        topics = {'coding': ('escapechar', 'quotechar'), 'debugging': ('server', '호스트 ID'),
                  'sql': ('JOIN', 'Aggregate'), 'algorithm': ('스케줄링', 'bisect'),
                  'incident': ('NGINX', 'IPv4Network')}
        for slug, markers in topics.items():
            with self.subTest(slug=slug):
                case = CASES[slug]
                first, second = evidence(case)
                self.assertEqual(evidence(case, 1), [first])
                self.assertNotEqual(first[0], second[0])
                for marker in markers:
                    self.assertTrue(any(marker in source for source, _ in (first, second)))

    def test_retrieval_uses_question_not_case_identity(self):
        query = replace(CASES['sql'], title='', question='csv.reader skipinitialspace escapechar')
        self.assertIn('escapechar', evidence(query, 1)[0][0])
        self.assertEqual(evidence(replace(query, question='zzz')), [])
        self.assertEqual(evidence(query, 0), [])
