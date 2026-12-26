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

    def test_explicit_tool_names_are_not_permissions_or_a_discovery_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp).resolve() / 'mcp.json'
            path.write_text('{}')
            for tools, expected in [
                (['read', {'name': 'list', 'args': ['private-value']}], ['list', 'read']),
                ({'query': {'env': 'private-value'}}, ['query']), ([], []), (None, None),
                (['query', 'query'], None), (['token=private-value'], None), ([42], None)
            ]:
                row = capabilities.server('OMP', path.name, path, 'qmd', {
                    'url': 'http://127.0.0.1:9999/mcp', 'version': '1.2.3', 'tools': tools,
                    'modes': {'readonly': {}}, 'default_mode': 'readonly'
                }, client=True)
                self.assertEqual(row['declaredTools'], expected)
                self.assertEqual((row['version'], row['defaultMode']), ('1.2.3', 'readonly'))
                self.assertIsNone(row['endpoint'])
                self.assertNotIn('private-value', str(row))

    def test_skill_requirements_are_literal_and_no_script_runs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            file = root / 'SKILL.md'
            file.write_text('---\nname: another\nmcp: ["qmd", "codegraph"]\npackages: installed, absent\n'
                            'allowed-tools: [mcp__qmd_query, token: private-value]\n---\nprivate-body')
            binary = root / 'installed'
            binary.write_text('#!/bin/sh\ntouch ' + str(root / 'executed'))
            binary.chmod(0o700)
            with patch.dict('os.environ', PATH=str(root)):
                detail = capabilities.skills.details(file)
            self.assertEqual(detail['fields'], {'name': 'another', 'mcp': 'qmd, codegraph', 'packages': 'installed, absent'})
            self.assertEqual(detail['executables'], {'installed': True, 'absent': False})
            self.assertNotIn('private-', str(detail))
            self.assertFalse((root / 'executed').exists())

    def test_shared_profile_distinguishes_disabled_from_enabled(self):
        servers = capabilities.shared_names('mcp:\n  a:\n    secrets: [hidden]\n  b:\n    disabled: true\nother:\n  c:')
        self.assertEqual(servers, {'a': {}, 'b': {'disabled': True}})
