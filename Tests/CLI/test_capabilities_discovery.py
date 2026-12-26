from contextlib import redirect_stderr
from io import StringIO
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import tempfile
from threading import Thread
import unittest
from unittest.mock import patch

import capabilities
import capabilities_mcp as mcp
import local_ai


def tool(name):
    return dict(name=name, description='Read notes', inputSchema=dict(type='object', properties={
        'path': {'type': 'string', 'default': 'never-emit-this-value'}}), annotations={'readOnlyHint': True})


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.server.seen.append((request, self.headers))
        if request['method'] == 'initialize':
            result = dict(protocolVersion='2025-06-18', serverInfo=dict(name='fixture', version='1.2.3'),
                          capabilities=self.server.capabilities)
        elif request['method'] == 'notifications/initialized':
            self.send_response(202)
            self.end_headers()
            return
        elif request['method'] == 'tools/list' and self.server.pages:
            result = self.server.pages.pop(0)
        else:
            self.send_error(405)
            return
        if isinstance(result, int):
            self.send_error(result)
            return
        self.send_response(200)
        if request['method'] == 'initialize':
            self.send_header('Mcp-Session-Id', 'session-not-for-display')
        if result == 'changed':
            self.send_header('Content-Type', 'text/event-stream')
            body = b'data: {"jsonrpc":"2.0","method":"notifications/tools/list_changed"}\n\n'
        else:
            self.send_header('Content-Type', 'application/json')
            body = json.dumps(dict(jsonrpc='2.0', id=request['id'], result=result)).encode()
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.http = HTTPServer(('127.0.0.1', 0), Handler)
        self.http.seen, self.http.pages = [], []
        self.http.capabilities = {'tools': {'listChanged': True}}
        worker = Thread(target=self.http.serve_forever, args=(0.01,), daemon=True)
        worker.start()
        self.addCleanup(self.http.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(self.http.shutdown)
        self.url = 'http://127.0.0.1:%d/mcp' % self.http.server_port
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.config = self.root / 'mcp.json'
        self.configure({'url': self.url})
        for method in (patch.object(capabilities.w, 'repo', side_effect=ValueError),
                       patch.object(local_ai, 'require_online', return_value=None),
                       patch.object(capabilities.graph_clients, 'clients', return_value=[('OMP', self.config)])):
            method.start()
            self.addCleanup(method.stop)

    def configure(self, settings):
        self.config.write_text(json.dumps({'mcpServers': {'fixture': settings}}))

    def assert_notice(self, args, text):
        with redirect_stderr(StringIO()) as stream:
            self.assertEqual(capabilities.main(args), 2)
        notice = stream.getvalue()
        self.assertTrue(notice.startswith('도구와 스킬: '))
        self.assertIn(text, notice)
        self.assertNotIn('never-emit', notice)

    def test_rejected_selections_explain_why_without_connecting(self):
        self.assert_notice(['--discover', 'never-emit'], 'ID')
        self.assert_notice(['--discover', '0' * 64], '--clients')
        for settings, reason in [({'url': self.url, 'enabled': False}, '비활성'),
                                 ({'command': 'never-emit'}, 'stdio'),
                                 ({'url': 'https://never-emit.example/mcp'}, '외부')]:
            self.configure(settings)
            item, = capabilities.catalog(['--clients'])['items']
            self.assert_notice(['--discover', item['identity'], '--clients'], reason)
        self.assertEqual(self.http.seen, [])

    def test_skill_read_failures_do_not_expose_file_contents(self):
        file = self.root / 'skills' / 'guide' / 'SKILL.md'
        file.parent.mkdir(parents=True)
        file.write_bytes(b'never-emit\xff')
        item = next(x for x in capabilities.catalog(['--clients'])['items'] if x['kind'] == '스킬')
        args = ['--skill', item['identity'], '--clients']
        self.assert_notice(args, 'UTF-8')
        with patch.object(capabilities.skills, 'document', side_effect=PermissionError('never-emit')):
            self.assert_notice(args, '읽기 권한')
        file.unlink()
        self.assert_notice(args, '스킬이 변경')

    def test_offline_and_config_race_discard_the_result(self):
        item, = capabilities.catalog(['--clients'])['items']
        args = ['--discover', item['identity'], '--clients']
        with patch.object(local_ai, 'require_online', side_effect=ValueError('never-emit')):
            self.assert_notice(args, '오프라인')
        self.assertEqual(self.http.seen, [])

        def changed(_):
            self.configure({'url': self.url, 'disabled': True})
            return dict(status='complete', tools=[tool('private')])
        with patch.object(mcp, 'discover', side_effect=changed):
            self.assert_notice(args, '폐기')

    def test_reveal_is_bound_to_the_original_file_without_opening_it(self):
        item, = capabilities.catalog(['--clients'])['items']
        args = ['--reveal', item['identity'], '--clients']
        with patch.object(capabilities.subprocess, 'run') as run:
            run.return_value.returncode = 0
            self.assertEqual(capabilities.catalog(args), {'revealed': True})
            self.assertEqual(run.call_args.args[0], ['/usr/bin/open', '-R', str(self.config)])
            self.config.unlink()
            self.config.symlink_to(self.root / 'another')
            self.assert_notice(args, '원본 위치')
            self.assertEqual(run.call_count, 1)
        self.assertEqual(self.http.seen, [])

    def test_connection_errors_are_distinct_and_redacted(self):
        for kind, reason in [(TimeoutError, '시간 초과'), (PermissionError, '접근 권한'),
                             (ConnectionRefusedError, '실행 중')]:
            with patch.object(mcp.Connection, 'request', side_effect=kind('never-emit')):
                result = mcp.discover(self.url)
            self.assertIn(reason, result['reason'])
            self.assertNotIn('never-emit', str(result))

    def test_user_approval_revalidated_before_three_page_listing(self):
        self.http.pages = [dict(tools=[tool('read')], nextCursor='a'), dict(tools=[], nextCursor='b'),
                           dict(tools=[tool('find')])]
        item, = capabilities.catalog(['--clients'])['items']
        self.assertEqual(self.http.seen, [])
        result = capabilities.catalog(['--discover', item['identity'], '--clients'])
        self.assertEqual((result['status'], result['pages'], result['version']), ('complete', 3, '1.2.3'))
        self.assertEqual([entry['name'] for entry in result['tools']], ['read', 'find'])
        self.assertEqual(result['tools'][0]['fields'], ['path'])
        self.assertNotIn('never-emit', str(result))
        self.assertNotIn('session-not-for-display', str(result))
        self.assertEqual([req['method'] for req, _ in self.http.seen],
                         ['initialize', 'notifications/initialized', 'tools/list', 'tools/list', 'tools/list'])
        self.assertEqual([req['params'] for req, _ in self.http.seen[2:]], [{}, {'cursor': 'a'}, {'cursor': 'b'}])
        for _, headers in self.http.seen[1:]:
            self.assertEqual(headers['Mcp-Session-Id'], 'session-not-for-display')
            self.assertEqual(headers['MCP-Protocol-Version'], '2025-06-18')
            self.assertIsNone(headers.get('Authorization'))

    def test_partial_and_revocation(self):
        for page, status, count in [(dict(tools=[], nextCursor='a'), 'partial', 1),
                                    (dict(tools=[tool('same')]), 'partial', 1),
                                    ('changed', 'changed', 0), (403, 'restricted', 0)]:
            with self.subTest(page=page):
                self.http.pages = [dict(tools=[tool('same')], nextCursor='a'), page]
                result = mcp.discover(self.url)
                self.assertEqual((result['status'], len(result['tools'])), (status, count))

    def test_unsupported_tools_and_limits_stop_listing(self):
        self.http.capabilities = {}
        result = mcp.discover(self.url)
        self.assertIn('미지원', result['reason'])
        self.assertEqual([req['method'] for req, _ in self.http.seen], ['initialize', 'notifications/initialized'])
        self.http.capabilities = {'tools': {}}
        self.http.pages = [dict(tools=[tool('first')], nextCursor='page2')]
        with patch.object(mcp, 'MAX_PAGES', 1):
            self.assertEqual(mcp.discover(self.url)['status'], 'partial')

    def test_no_approval_from_project_or_changed_config(self):
        project, = capabilities.inventory([('project', self.root)])['items']
        self.assertIsNone(project['endpoint'])
        item, = capabilities.catalog(['--clients'])['items']
        self.configure({'url': self.url, 'headers': {'Authorization': 'do-not-display'}})
        self.assert_notice(['--discover', item['identity'], '--clients'], 'MCP 설정이 변경')
        for config in ({'url': self.url, 'disabled': True}, {'url': self.url, 'command': 'no'},
                       {'url': self.url + '?token=private'}, {'url': self.url.replace('127.0.0.1', 'example.org')},
                       {'url': self.url, 'headers': {'Authorization': 'do-not-display'}}):
            self.configure(config)
            item, = capabilities.catalog(['--clients'])['items']
            self.assertIsNone(item['endpoint'])
            self.assertNotIn('do-not-display', str(item))
        self.assertEqual(self.http.seen, [])

    def test_skill_aliases_conflicts_and_untrusted_scripts(self):
        first = self.root / '.agents/skills/guide'
        second = self.root / '.omp/skills/guide'
        for folder in (first, second):
            folder.mkdir(parents=True)
        (first / 'SKILL.md').write_text('---\ndescription: Read locally\nallowed-tools: Bash\n---\nprivate-body')
        (second / 'SKILL.md').write_text('---\ndescription: token=private-token\n---\n')
        (first / 'scripts').mkdir()
        marker = self.root / 'executed'
        script = first / 'scripts/no.sh'
        script.write_text('#!/bin/sh\ntouch ' + str(marker))
        script.chmod(0o700)
        (self.root / '.claude').mkdir()
        (self.root / '.claude/skills').symlink_to('../.agents/skills')
        (first.parent / 'escape').symlink_to(self.root.parent)
        (first.parent / 'loop').symlink_to('loop')
        with patch.object(capabilities.w, 'repo', side_effect=lambda name: self.root if name == 'maru-workbench' else self.root/'missing'):
            result = capabilities.catalog([])
            items = [x for x in result['items'] if x['kind'] == '스킬']
            self.assertEqual([len(x['aliases']) for x in items], [2, 1])
            self.assertNotEqual(items[0]['identity'], items[1]['identity'])
            self.assertTrue(result['issues'])
            self.assertNotIn('Read locally', str(result))
            detail = capabilities.catalog(['--skill', items[0]['identity']])
            self.assertEqual(detail['fields']['description'], 'Read locally')
            self.assertEqual(detail['scripts'], ['scripts/no.sh'])
            self.assertNotIn('private-body', str(detail))
            self.assertNotIn('private-token', str(capabilities.catalog(['--skill', items[1]['identity']])))
            (first / 'SKILL.md').write_text('new version')
            with self.assertRaises(ValueError):
                capabilities.catalog(['--skill', items[0]['identity']])
        self.assertFalse(marker.exists())
        self.assertEqual(self.http.seen, [])
