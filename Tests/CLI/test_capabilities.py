import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import capabilities


class DeclarationTests(unittest.TestCase):
    def test_declarations_never_expose_arguments_or_read_linked_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            (root / '.mcp.json').write_text(json.dumps({'mcpServers': {
                'sample': {'command': 'no-command', 'args': ['do-not-display'], 'env': {'x': 'hidden-value'}}}}))
            (root / 'mcp.json').symlink_to(root / '.mcp.json')
            skill = root / '.agents/skills/guide'
            skill.mkdir(parents=True)
            (skill / 'SKILL.md').write_text('do-not-display')
            result = capabilities.inventory([('project', root)])
            self.assertEqual([item['name'] for item in result['items']], ['sample', 'guide'])
            self.assertNotIn('do-not-display', str(result))
            self.assertNotIn('hidden-value', str(result))
            self.assertTrue(result['issues'])

    def test_client_comparison_keeps_namespaces_and_never_returns_environment(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            file = root/'mcp.json'
            file.write_text(json.dumps({'mcpServers': {'abc': {'disabled': True, 'env': {'key': 'not-public'}}}}))
            config = root/'config.toml'
            config.write_text('[mcp_servers.abc]\ncommand="not-public"\n')
            with patch.object(capabilities.graph_clients, 'clients', return_value=[('OMP', file), ('Codex', config)]):
                items, issues = capabilities.client_inventory()
            self.assertFalse(issues)
            self.assertEqual([(x['scope'], x['name'], x['state']) for x in items],
                             [('OMP', 'abc', '비활성'), ('Codex', 'abc', '설정됨')])
            self.assertNotIn('not-public', str(items))

    def test_shared_profile_distinguishes_disabled_from_enabled(self):
        servers = capabilities.shared_names('mcp:\n  a:\n    secrets: [hidden]\n  b:\n    disabled: true\nother:\n  c:')
        self.assertEqual(servers, {'a': {}, 'b': {'disabled': True}})
