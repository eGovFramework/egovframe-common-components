import json
from pathlib import Path
import tempfile
import unittest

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

    def test_shared_profile_distinguishes_disabled_from_enabled(self):
        servers = capabilities.shared_names('mcp:\n  a:\n    secrets: [hidden]\n  b:\n    disabled: true\nother:\n  c:')
        self.assertEqual(servers, {'a': {}, 'b': {'disabled': True}})
