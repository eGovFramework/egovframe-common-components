from lab_runner_case import LabRunnerCase
from unittest.mock import patch

import lab_runner as runner


class LabRunner(LabRunnerCase):
    def test_json_input_is_data(self):
        data = {'__proto__': {'polluted': True}, 'key': ['한글\n\0";throw 0;//', 2.5, False, None]}
        self.assertEqual(runner.run('const solve = x => [x, !!x.polluted]', data),
                         {'value': [data, False]})
        self.assertEqual(runner.run('function solve() {return null}', None), {'value': None})

    def test_no_host_bindings_or_state_between_calls(self):
        source = '''function solve(x) {
          globalThis.count = (globalThis.count || 0) + 1;
          return [count, x, typeof require, typeof process, typeof fetch, typeof $];
        }'''
        for value in [1, 2]:
            self.assertEqual(runner.run(source, value), {'value': [1, value] + ['undefined'] * 4})
        self.assertIn('solve', runner.run('function other() {}', 1)['error'])

    def test_diagnostics_do_not_repeat_model_text(self):
        self.assertIn('SyntaxError', runner.run('function solve( {', 0)['error'])
        for source in ['throw "PRIVATE"', 'function solve(x) {throw Error(x)}']:
            error = runner.run(source, 'PRIVATE')['error']
            self.assertIn('실행 오류', error)
            self.assertNotIn('PRIVATE', error)

    def test_runtime_feedback_has_type_and_source_line_only(self):
        error = runner.run('function solve(x) {\n  return x.private.secret;\n}', {})['error']
        self.assertIn('TypeError', error)
        self.assertIn('2행', error)
        self.assertNotIn('private', error)
        forged = 'function solve(){throw {name:"PRIVATE", line:"PRIVATE", message:"PRIVATE"}}'
        self.assertNotIn('PRIVATE', runner.run(forged, None)['error'])

    def test_reject_lossy_or_async_results(self):
        for expr in ['undefined', '[Infinity]', '({a: NaN})', '({x: undefined})', '1n',
                     'Promise.resolve(1)', 'new Set()', '(() => {let x = {}; return x.a = x})()']:
            with self.subTest(expr=expr):
                self.assertIn('반환', runner.run('const solve = () => ' + expr, 0)['error'])

    def test_output_limit_is_utf8_bytes(self):
        self.assertEqual(runner.run("const solve = () => Array(20000).fill(false)", 0)['value'], [False]*20000)
        self.assertIn('출력', runner.run("const solve = () => '가'.repeat(44000)", 0)['error'])

    def test_peak_memory_and_recursive_calls_are_bounded(self):
        source = '''function solve() {
          const blocks = [];
          for (let i=0; i<144; i++) blocks.push(new Uint8Array(1048576).fill(1));
          return blocks.length;
        }'''
        self.assertIn('메모리', runner.run(source, 0)['error'])
        self.assertIn('error', runner.run('function solve() {return 1 + solve()}', 0))

    def test_infinite_loop_is_killed_and_next_invocation_is_clean(self):
        self.assertIn('시간 제한', runner.run('function solve() {while (true) {}}', 0)['error'])
        self.assertEqual(runner.run('const solve = x => x + 1', 3), {'value': 4})

    def test_absent_helper_and_failed_start_are_not_solution_errors(self):
        for helper in ['/nonexistent/MaruLabRunner', '/usr/bin/false']:
            with self.subTest(helper=helper), patch.object(runner, 'HELPER', helper):
                with self.assertRaises(ValueError):
                    runner.run('const solve = () => true', 0)
