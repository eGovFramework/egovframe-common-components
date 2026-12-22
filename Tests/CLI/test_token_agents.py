import json
import os
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import studio
import token_agents as agents


class TokenAgents(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.project = self.home/'project'
        self.project.mkdir()
        self.bins = {tool: str(self.home/'private tools'/tool) for tool in agents.LABELS}
        self.index = (['--index', 'maru-docs', 'mcp'],
                      {'QMD_CONFIG_DIR': str(self.project/'isolated docs'),
                       'XDG_CACHE_HOME': str(self.project/'cache')})
        for context in (patch.multiple(agents.w, HOME=self.home, STATE=self.home/'state'),
                        patch.object(agents.shutil, 'which', return_value='/tool'),
                        patch.object(agents.token_docs, 'mcp_config', side_effect=lambda folder: self.index)):
            context.start()
            self.addCleanup(context.stop)

    def page(self):
        page = studio.Page('tokens', self.project)
        agents.panel(page, self.bins)
        return page

    def apply(self, action):
        page = self.page()
        preview = page.execute(action)
        self.page().execute(action, preview['token'])

    def test_guidance_preserves_existing_instructions_and_external_edits(self):
        for agent, filename in [('omp', '.omp/agent/AGENTS.md'), ('claude', '.claude/CLAUDE.md'),
                                ('codex', '.codex/AGENTS.md')]:
            with self.subTest(agent=agent):
                path = self.home/filename
                path.parent.mkdir(parents=True)
                path.write_bytes(b'original\r\ntext')
                self.apply('token-on-'+agent+'-rtk')
                self.assertIn(self.bins['rtk'], path.read_text())
                self.assertNotIn('token-on-'+agent+'-rtk', self.page().actions)
                path.write_bytes(path.read_bytes()+b'more')
                self.assertNotIn('token-undo-'+agent+'-rtk', self.page().actions)
                self.apply('token-off-'+agent+'-rtk')
                self.assertEqual(path.read_bytes(), b'original\r\ntextmore')

    def test_claude_undo_is_private_and_byte_exact(self):
        path = self.home/'.claude.json'
        original = b'{"oauthAccount":{"secret":"sensitive"}, "mcpServers":{"other":{"command":"x"}}}'
        path.write_bytes(original)
        self.apply('token-on-claude-context-mode')
        servers = json.loads(path.read_text())['mcpServers']
        self.assertEqual(servers['other'], {'command': 'x'})
        self.assertEqual(servers['context-mode']['args'], ['server', '--agent', 'claude-code'])
        backup, = (self.home/'state/token-agents').iterdir()
        self.assertEqual(backup.stat().st_mode & 0o077, 0)
        page = self.page()
        self.assertNotIn('sensitive', json.dumps([page.rows, [page.execute(key) for key in page.actions]]))
        self.apply('token-undo-claude-context-mode')
        self.assertEqual(path.read_bytes(), original)

    def test_isolated_index_required_even_during_restore(self):
        path = self.home/'.omp/agent/mcp.json'
        self.apply('token-on-omp-context-mode')
        self.apply('token-on-omp-qmd')
        servers = json.loads(path.read_text())['mcpServers']
        self.assertEqual(servers['context-mode']['args'], ['server', '--agent', 'omp'])
        self.assertEqual(servers['qmd']['args'], self.index[0])
        self.assertEqual(servers['qmd']['env'], self.index[1])
        self.index = None
        self.apply('token-off-omp-qmd')
        self.assertEqual(json.loads(path.read_text())['mcpServers'], {'context-mode': servers['context-mode']})
        self.assertNotIn('token-on-omp-qmd', self.page().actions)
        self.assertNotIn('token-undo-omp-qmd', self.page().actions)

    def test_hook_alias_disabled_server_and_link_block_changes(self):
        omp = self.home/'.omp/agent'
        omp.mkdir(parents=True)
        (omp/'.mcp.json').write_text('{"mcpServers":{"search":{"command":"/bin/qmd"}}}')
        (omp/'mcp.json').write_text('{"mcpServers":{"context-mode":{"disabled":true}}}')
        (self.home/'.claude').mkdir()
        (self.home/'.claude/settings.json').write_text('{"hooks":{"PreToolUse":[{"command":"rtk rewrite"}]}}')
        (self.home/'.codex').mkdir()
        (self.home/'.codex/config.toml').symlink_to(omp/'mcp.json')
        blocked = {'token-on-omp-qmd', 'token-on-omp-context-mode', 'token-on-claude-rtk', 'token-on-codex-qmd'}
        self.assertFalse(blocked & self.page().actions.keys())
        self.assertIn('token-on-claude-context-mode', self.page().actions)

    def test_external_changes_and_duplicate_keys_are_protected(self):
        path = self.home/'.claude.json'
        key = 'token-on-claude-context-mode'
        page = self.page()
        token = page.execute(key)['token']
        path.write_text('{"new":true}')
        with self.assertRaises(ValueError):
            page.execute(key, token)
        with self.assertRaises(ValueError):
            self.page().execute(key, token)
        self.assertEqual(path.read_text(), '{"new":true}')
        path.write_text('{"mcpServers":{},"mcpServers":{}}')
        self.assertNotIn(key, self.page().actions)
        path.unlink()
        self.apply(key)
        data = json.loads(path.read_text())
        data['mcpServers']['context-mode']['disabled'] = True
        path.write_text(json.dumps(data))
        page = self.page()
        self.assertNotIn('token-off-claude-context-mode', page.actions)
        self.assertNotIn('token-undo-claude-context-mode', page.actions)

    @unittest.skipUnless(shutil.which('codex'), 'Codex CLI required')
    def test_codex_isolated_cli_preserves_other_servers_and_comments(self):
        path = self.home/'.codex/config.toml'
        path.parent.mkdir()
        original = '# keep me\n[mcp_servers.local]\ncommand = "/bin/echo"\n'
        path.write_text(original)
        with patch.dict(os.environ, HOME=str(self.home), CODEX_HOME=str(path.parent)):
            self.apply('token-on-codex-context-mode')
            import subprocess
            server = json.loads(subprocess.check_output(['codex', 'mcp', 'get', 'context-mode', '--json'],
                                                        cwd=self.home))['transport']
            self.assertEqual(server['args'], ['server', '--agent', 'codex'])
            self.apply('token-on-codex-qmd')
            self.assertIn('QMD_CONFIG_DIR', path.read_text())
            self.apply('token-off-codex-context-mode')
            text = path.read_text()
            self.assertTrue(text.startswith(original))
            self.assertNotIn('context-mode', text)
            self.assertIn('maru-docs', text)
            self.apply('token-off-codex-qmd')
            self.assertEqual(path.read_text(), original)
