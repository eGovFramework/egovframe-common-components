import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import agent_board
import agent_claude as claude


class ClaudeHooks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.project = self.home / '작업 $(touch injected)'
        self.project.mkdir()
        self.env = {'HOME': str(self.home), 'CLAUDE_CONFIG_DIR':str(self.home/'.claude'),
                    'CLAUDE_PROJECT_DIR': str(self.project)}
        env = patch.dict(os.environ, self.env)
        env.start()
        self.addCleanup(env.stop)
        record = patch.object(agent_board, 'record')
        self.record = record.start()
        self.addCleanup(record.stop)
        self.settings = json.loads(claude.settings(self.project))

    def command(self, name, settings=None):
        return (settings or self.settings)['hooks'][name][0]['hooks'][0]['command']

    def send(self, name, settings=None, **fields):
        self.record.reset_mock()
        payload = dict(session_id='private-session', cwd=str(self.project), hook_event_name=name)
        payload.update(fields)
        claude.hook(payload, *shlex.split(self.command(name, settings))[-2:])
        if not self.record.called:
            return None
        self.assertEqual(self.record.call_count, 1)
        project, pid, event = self.record.call_args.args
        self.assertEqual((project, pid), (str(self.project), os.getppid()))
        return event

    def test_shell_is_replaced_even_with_an_unusual_bundle_path(self):
        probe = self.home / "MARU's app $(touch injected).py"
        probe.write_text('import os,sys; print(os.getppid(),sys.flags.isolated)')
        with patch.object(claude, '__file__', str(probe)):
            settings = json.loads(claude.settings(self.project))
        cmd = self.command('PreToolUse', settings)
        result = subprocess.run(['/bin/sh', '-c', cmd], cwd=self.home, env=self.env,
                                text=True, capture_output=True, timeout=3, check=True)
        self.assertEqual(result.stdout.strip(), f'{os.getpid()} 1')
        self.assertFalse((self.home / 'injected').exists())
        probe.unlink()
        missing = subprocess.run(['/bin/sh', '-c', cmd], cwd=self.home, env=self.env,
                                 capture_output=True, timeout=3)
        self.assertEqual((missing.returncode, missing.stdout, missing.stderr), (0, b'', b''))

    def test_observer_never_returns_a_permission_decision_on_bad_input(self):
        result = subprocess.run(['/bin/sh', '-c', self.command('PermissionRequest')], cwd=self.project,
                                env=self.env, input=b'{"private":', capture_output=True, timeout=3)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b'', b''))
        self.assertFalse((self.home / '.claude').exists())

    def test_resume_and_concurrent_launch_never_join_an_old_run(self):
        lead = self.send('SessionStart', agent_type='reviewer', model='claude-opus-4-6[1m]')
        self.assertEqual((lead['id'], lead['parent'], lead['role'], lead['model']),
                         (lead['run'], '', 'lead', 'claude-opus-4-6'))
        self.assertRegex(lead['run'], r'^[a-f0-9]{32}$')
        self.assertNotEqual(self.send('SessionStart', session_id='other')['run'], lead['run'])
        other = json.loads(claude.settings(self.project))
        self.assertNotEqual(self.send('SessionStart', other)['run'], lead['run'])
        self.assertEqual(self.send('UserPromptSubmit', prompt='private')['run'], lead['run'])
        self.project.rename(self.home / 'old')
        self.project.mkdir()
        self.assertIsNone(self.send('SessionEnd'))

    def test_child_activity_uses_launch_root_not_tool_cwd_and_no_raw_payload(self):
        lead = self.send('SessionStart')
        folder = self.project / 'Sources'
        folder.mkdir()
        child = dict(agent_id='private-child', agent_type='private-plugin:reviewer')
        start = self.send('SubagentStart', **child)
        edit = self.send('PreToolUse', **child, cwd=str(folder), tool_name='Edit',
                         tool_input=dict(file_path='App.swift', new_string='private'), model='private')
        end = self.send('SubagentStop', **child, last_assistant_message='private',
                        agent_transcript_path='/private/log')
        self.assertNotEqual(start['id'], lead['id'])
        for event in (start, edit, end):
            self.assertEqual((event['id'], event['parent'], event['run'], event['role']),
                             (start['id'], lead['id'], lead['id'], 'review'))
            self.assertNotIn('private', json.dumps(event))
        self.assertEqual((edit['stage'], edit['file']), ('edit', 'Sources/App.swift'))
        self.assertEqual((end['state'], end['stage']), ('done', 'finish'))
        self.assertIsNone(self.send('SubagentStop'))
        self.assertEqual(self.send('SubagentStart', agent_id='other', agent_type='Explore')['role'], 'scout')

    def test_only_safe_project_file_references_cross_the_boundary(self):
        (self.project / 'link').symlink_to(self.home)
        for path in ('.env.local', 'private_key.txt', '../outside.py', 'link/outside.py', '/tmp/outside.py'):
            event = self.send('PreToolUse', tool_name='Read', tool_input=dict(file_path=path))
            self.assertEqual(event['file'], '')
        event = self.send('PreToolUse', tool_name='Write', tool_input=dict(file_path=str(self.project / 'ok.py')))
        self.assertEqual(event['file'], 'ok.py')

    def test_tool_failure_is_not_session_failure_and_stop_is_not_exit(self):
        for name, state, stage in (
                ('PreToolUse', 'running', 'command'), ('PermissionRequest', 'blocked', 'ask'),
                ('PermissionDenied', 'running', 'error'), ('PostToolUseFailure', 'running', 'error'),
                ('PostToolUse', 'running', 'work'), ('StopFailure', 'failed', 'error'),
                ('Interrupt', 'interrupted', 'stop'), ('Stop', 'waiting', 'finish'), ('SessionEnd', 'done', 'stop')):
            event = self.send(name, tool_name='Bash', tool_input=dict(command='private'),
                              error='private', tool_response='private', last_assistant_message='private')
            self.assertEqual((event['state'], event['stage']), (state, stage))
            self.assertNotIn('private', json.dumps(event))

    def test_interrupted_tool_is_interrupted_until_next_activity(self):
        event = self.send('PostToolUseFailure', is_interrupt=True)
        self.assertEqual((event['state'], event['stage']), ('interrupted', 'stop'))
        self.assertEqual(self.send('PreToolUse', tool_name='Read')['state'], 'running')

    def test_question_and_plan_approval_wait_as_blocked(self):
        for tool in ('AskUserQuestion', 'ExitPlanMode'):
            event = self.send('PreToolUse', tool_name=tool, tool_input=dict(question='private'))
            self.assertEqual((event['state'], event['stage']), ('blocked', 'ask'))
            self.assertNotIn('private', json.dumps(event))
            self.assertEqual(self.send('PostToolUse', tool_name=tool)['state'], 'running')

    def test_prompt_only_selects_a_fixed_korean_category(self):
        for prompt, title in (
                ('로그인 기능을 구현해줘', '기능 구현'), ('저장 오류 고쳐줘', '오류 수정'),
                ('Please run the tests', '동작 검증'), ('변경 사항을 리뷰해줘', '변경 사항 검토'),
                ('관련 자료를 조사해줘', '자료 조사'), ('Please address this', '프로젝트 작업'),
                ('수정하지 말고 개수와 합계를 조사해줘','데이터 집계'),
                ('수정 없이 관련 자료를 조사해줘','자료 조사'),
                ('Use WarehouseAudit to compute net values, check totals. Never edit.', '데이터 집계'),
                ('Please address WarehouseAudit and StockCount in Prefix test.py','프로젝트 작업'),
                ('비밀 token abc /tmp/example/x', '프로젝트 작업'), ('', '프로젝트 작업'), (None, '프로젝트 작업'),
                (['구현'], '프로젝트 작업'), ('x' * 5000 + '구현', '프로젝트 작업')):
            event = self.send('UserPromptSubmit', prompt=prompt)
            self.assertEqual(event['title'], title)
            self.assertEqual((event['state'], event['stage']), ('running', 'work'))
            self.assertNotIn('token', json.dumps(event))
        self.assertNotIn('title', self.send('PreToolUse', tool_name='Bash'))

    def test_status_command_does_not_replace_custom_or_unreadable_settings(self):
        self.assertIn('statusLine',self.settings)
        for directory in (self.home,self.project):
            settings = directory/'.claude/settings.json'
            settings.parent.mkdir()
            for raw in ('{"statusLine":{"command":"user-command"}}','{incomplete'):
                settings.write_text(raw)
                self.assertNotIn('statusLine',json.loads(claude.settings(self.project)))
                self.assertEqual(settings.read_text(),raw)
            settings.unlink()
            settings.symlink_to(self.home/'data')
            self.assertNotIn('statusLine',json.loads(claude.settings(self.project)))
            settings.unlink()

    def test_stop_rejects_only_explicit_refusal_and_never_exports_it(self):
        for text in ('상위 지침상 요청하신 방식으로는 위임할 수 없습니다.', 'I cannot delegate this task.'):
            event = self.send('Stop',last_assistant_message=text)
            self.assertEqual((event['state'],event['stage']),('waiting','refused'))
            self.assertNotIn(text,str(event))
        self.assertEqual(self.send('Stop',last_assistant_message='Example: I cannot delegate')['stage'],'finish')
        self.assertEqual(self.send('SubagentStop',agent_id='child',
                                   last_assistant_message='위임할 수 없습니다.')['state'],'failed')
        self.assertNotIn('title',self.send('UserPromptSubmit',prompt='<task-notification>private</task-notification>'))

    def test_completed_foreground_request_has_cache_inclusive_usage_and_no_result_text(self):
        child = self.send('SubagentStart',agent_id='child',agent_type='Explore',description='private')
        self.assertNotIn('private',str(child))
        response = dict(status='completed',agentId='child',content='private',
                        usage=dict(input_tokens=7,cache_read_input_tokens=11,cache_creation_input_tokens=2,output_tokens=3))
        with patch('agent_activity.claude_usage') as report:
            self.send('PostToolUse',tool_name='Agent',tool_response=response)
            report.assert_called_once_with(self.project,os.getppid(),child['run'],child['id'],20,3)
            report.reset_mock()
            self.send('PostToolUse',tool_name='Agent',tool_response=dict(response,status='async_launched'))
            report.assert_not_called()

    def test_completed_child_usage_timeout_does_not_drop_delegation_recovery(self):
        def timeout(*args):
            self.assertTrue(self.record.call_args.args[2]['delegated'])
            raise subprocess.TimeoutExpired('ps',2)
        response = dict(status='completed',agentId='worker',usage=dict(input_tokens=1,output_tokens=2))
        with patch('agent_activity.claude_usage',side_effect=timeout) as usage:
            event = self.send('PostToolUse',tool_name='Agent',tool_response=response)
        usage.assert_called_once()
        self.assertEqual((event['stage'],event['state']),('work','running'))

    def test_status_never_uses_cwd_or_a_replaced_checkout(self):
        args = shlex.split(self.settings['statusLine']['command'])[-3:-1]
        lead = self.send('SessionStart')
        data = dict(session_id='private-session',workspace=dict(project_dir=str(self.project)),cwd='/tmp/private',
                    cost=dict(total_cost_usd=0.002),context_window=dict(total_input_tokens=80,total_output_tokens=9))
        with patch('agent_activity.claude_usage') as report:
            claude.status(data,*args)
            report.assert_called_once_with(self.project,os.getppid(),lead['run'],lead['run'],80,9,0.002,model='')
            self.project.rename(self.home/'before')
            self.project.mkdir()
            claude.status(data,*args)
            self.assertEqual(report.call_count,1)

    def test_status_uses_reported_model_id_not_display_name_or_alias(self):
        args = shlex.split(self.settings['statusLine']['command'])[-3:-1]
        data = dict(session_id='private-session',workspace=dict(project_dir=str(self.project)))
        with patch('agent_activity.claude_usage') as report:
            for value,expected in [('claude-opus-5-6[1m]','claude-opus-5-6'),('claude-sonnet-5-6','claude-sonnet-5-6'),
                                   ('opus',''),('private',''),(None,'')]:
                claude.status(dict(data,model=dict(id=value,display_name='private')),*args)
                self.assertEqual(report.call_args.kwargs['model'],expected)

    def test_optional_detail_failures_keep_the_state_event(self):
        with patch.object(claude, '_file', side_effect=ImportError), \
                patch.object(claude, '_is_claude', side_effect=ImportError):
            event = self.send('PreToolUse', tool_name='Edit', model='claude-opus-4-6',
                              tool_input=dict(file_path='a.py'))
        self.assertEqual((event['state'], event['stage'], event['file']), ('running', 'edit', ''))
        self.assertNotIn('model', event)
