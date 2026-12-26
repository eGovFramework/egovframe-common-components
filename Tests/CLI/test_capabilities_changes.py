import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import capabilities
import capabilities_changes as changes
import token_agents as owner


class ConnectionChanges(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.path = self.home / '.omp/agent/mcp.json'
        self.path.parent.mkdir(parents=True)
        self.binary = self.home / 'context-mode'
        self.binary.write_text('never execute this')
        self.spec = dict(command=str(self.binary), args=['server', '--agent', 'omp'], type='stdio')
        for context in (patch.multiple(owner.w, HOME=self.home, STATE=self.home / 'state'),
                        patch.object(capabilities.graph_clients, 'clients', return_value=[('OMP', self.path)]),
                        patch.object(changes.token_runtime, 'executable', return_value=self.binary)):
            context.start()
            self.addCleanup(context.stop)

    def preview(self):
        review = capabilities.catalog(['--changes', '--clients'])
        self.assertNotIn(str(self.home), str(review))
        self.assertNotIn('private-value', str(review))
        return review['changes']

    def apply(self, plan):
        return capabilities.catalog(['--apply', plan['token'], '--clients'])

    def register(self):
        owner._File('omp', self.path).change('context-mode', self.spec)

    def test_only_owned_entry_changes_and_approved_restore_is_byte_exact(self):
        original = b'{"oauth":"private-value", "mcpServers":{"mine":{"command":"no"}}}\r\n'
        self.path.write_bytes(original)
        self.register()
        registered = self.path.read_bytes()
        plan, = self.preview()
        self.assertFalse(plan['restore'])
        self.assertEqual(self.path.read_bytes(), registered)
        with self.assertRaisesRegex(ValueError, '--clients'):
            capabilities.catalog(['--apply', plan['token']])
        self.assertEqual(self.path.read_bytes(), registered)
        self.apply(plan)
        self.assertEqual(self.path.read_bytes(), original)
        with self.assertRaises(ValueError):
            self.apply(plan)
        undo, = self.preview()
        self.assertTrue(undo['restore'])
        self.apply(undo)
        self.assertEqual(self.path.read_bytes(), registered)

    def test_rejects_unowned_or_edited_registration_and_changed_binary(self):
        self.path.write_text(json.dumps({'mcpServers': {'context-mode': self.spec}}))
        self.assertEqual(self.preview(), [])
        self.path.unlink()
        self.register()
        plan, = self.preview()
        self.binary.write_text('replacement')
        with self.assertRaises(ValueError):
            self.apply(plan)
        self.spec['disabled'] = True
        edited = json.dumps({'mcpServers': {'context-mode': self.spec}})
        self.path.write_text(edited)
        self.assertEqual(self.preview(), [])
        self.assertEqual(self.path.read_text(), edited)

    def test_restoration_is_blocked_by_alias_and_foreign_changes(self):
        self.register()
        self.apply(self.preview()[0])
        self.assertFalse(self.path.exists())
        undo, = self.preview()
        other = self.path.with_name('.mcp.json')
        other.write_text('{"mcpServers":{"alias":{"command":"context-mode"}}}')
        self.assertEqual(self.preview(), [])
        other.unlink()
        self.path.write_text('{"new":true}')
        with self.assertRaises(ValueError):
            self.apply(undo)
        self.assertEqual(self.path.read_text(), '{"new":true}')
        self.assertEqual(self.preview(), [])

    def test_tampered_backup_cannot_change_other_entries(self):
        self.register()
        self.apply(self.preview()[0])
        config = owner._File('omp', self.path)
        backup = config.state
        before = json.loads(backup['before'])
        before['mcpServers']['other'] = {'command': 'private-value'}
        backup['before'] = json.dumps(before)
        config.record.write_text(json.dumps(backup))
        self.assertEqual(self.preview(), [])
        self.assertFalse(self.path.exists())

    def test_verification_failure_recovers_only_if_no_writer_followed(self):
        self.register()
        before = self.path.read_bytes()
        with patch.object(changes, '_verified', return_value=False):
            with self.assertRaisesRegex(ValueError, '복원'):
                self.apply(self.preview()[0])
        self.assertEqual(self.path.read_bytes(), before)
        apply_change = owner._File.change

        def external_write(config, tool, spec):
            apply_change(config, tool, spec)
            self.path.write_text('{"external":true}')

        with patch.object(owner._File, 'change', external_write):
            with self.assertRaisesRegex(ValueError, '중단'):
                self.apply(self.preview()[0])
        self.assertEqual(self.path.read_text(), '{"external":true}')

    def test_qmd_needs_the_same_isolated_project_index(self):
        index = self.home / 'db'
        index.write_bytes(b'index')
        args, env = ['--index', 'maru-docs', 'mcp'], {'INDEX_PATH': str(index)}
        owner._File('omp', self.path).change('qmd', dict(command=str(self.binary), args=args, env=env, type='stdio'))
        clients = {('OMP', self.path)}
        self.assertEqual(self.preview(), [])
        with patch.object(owner.token_docs, 'mcp_config', return_value=(args, env)):
            plan, = changes.manage(self.home, clients, None)['changes']
            changes.manage(self.home, clients, plan['token'])
            undo, = changes.manage(self.home, clients, None)['changes']
            index.write_bytes(b'new index')
            with self.assertRaises(ValueError):
                changes.manage(self.home, clients, undo['token'])
        self.assertFalse(self.path.exists())
