import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import studio
import token_docs as docs


class TokenDocuments(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.folder = self.base / 'project'
        self.source = self.folder / 'docs'
        self.source.mkdir(parents=True)
        (self.folder / '.git').mkdir()
        self.guide = self.source / 'guide.md'
        self.guide.write_text('# Guide\nBlueberries grow here.\n')
        storage = patch.object(docs, 'ROOT', self.base / 'MARU QMD')
        storage.start()
        self.addCleanup(storage.stop)
        self.cli = os.environ.get('MARU_TEST_QMD', '/usr/bin/false')

    def page(self, query=''):
        page = studio.Page('tokens', self.folder, query)
        docs.panel(page, {'qmd': self.cli})
        return page

    def apply(self, key, query=''):
        token = self.page(query).execute(key)['token']
        return self.page(query).execute(key, token)['message']

    def test_approval_rejects_changed_documents_and_redirected_storage(self):
        page = self.page()
        token = page.execute('qmd-add')['token']
        self.assertFalse(docs.ROOT.exists())
        (self.source / 'new.md').write_text('not approved')
        with self.assertRaisesRegex(ValueError, '상태 변경'):
            self.page().execute('qmd-add', token)
        docs.ROOT.symlink_to(self.folder)
        self.assertNotIn('qmd-add', self.page().actions)
        with self.assertRaises(ValueError):
            page.execute('qmd-add', token)
        self.assertEqual(set(self.folder.iterdir()), {self.source, self.folder / '.git'})

    def test_linked_docs_and_non_git_projects_are_blocked(self):
        moved = self.base / 'other'
        self.source.rename(moved)
        self.source.symlink_to(moved)
        self.assertNotIn('qmd-add', self.page().actions)
        self.source.unlink()
        moved.rename(self.source)
        (self.folder / '.git').rmdir()
        self.assertNotIn('qmd-add', self.page().actions)
        (self.folder / '.git').symlink_to(moved)
        self.assertNotIn('qmd-add', self.page().actions)

    def test_only_safe_markdown_is_passed_to_indexer(self):
        outside = self.base / 'outside'
        outside.mkdir()
        target = outside / 'outside.md'
        target.write_text('not approved')
        (self.source / 'link.md').symlink_to(target)
        (self.source / 'redirect').symlink_to(outside)
        os.link(target, self.source / 'alias.md')
        for name in ['.hidden.md', 'secret.md', 'password.md', 'private/draft.md', 'draft.txt', '.ssh/note.md']:
            path = self.source / name
            path.parent.mkdir(exist_ok=True)
            path.write_text('not approved')
        (self.source / 'config.md').write_text('api_key = sample')
        (self.source / 'bad.md').write_bytes(b'\xff')
        (self.source / 'nested').mkdir()
        self.guide.rename(self.source / 'nested/guide.md')
        snapshot = self.base / 'snapshot'
        docs._scan(self.folder, snapshot)
        self.assertEqual([p.relative_to(snapshot).as_posix() for p in snapshot.rglob('*') if p.is_file()],
                         ['nested/guide.md'])
        self.assertNotIn(str(outside), json.dumps(self.page().rows))

    def test_failed_update_does_not_leave_plaintext(self):
        self.cli = '/usr/bin/false'
        with self.assertRaisesRegex(ValueError, 'QMD 실행 실패'):
            self.apply('qmd-add')
        self.assertEqual(list(docs.ROOT.iterdir()), [])
        self.assertIsNone(docs.mcp_config(self.folder))

    @unittest.skipUnless(os.environ.get('MARU_TEST_QMD'), 'Set MARU_TEST_QMD to a QMD 2.9.0 executable')
    def test_qmd_keyword_lifecycle_and_isolation(self):
        foreign = self.base / 'other-index.sqlite'
        foreign.write_bytes(b'other index')
        (self.folder / '.qmd').mkdir()
        (self.folder / '.qmd/index.yml').write_text('collections: {}')
        with patch.dict(os.environ, INDEX_PATH=str(foreign), QMD_CONFIG_DIR=str(self.folder / '.qmd')):
            self.apply('qmd-add')
            args, env = docs.mcp_config(self.folder)
            self.assertNotEqual(env['INDEX_PATH'], str(foreign))
            self.assertIn('색인 1개', self.page().rows[0]['detail'])
            self.assertIn('guide.md', self.apply('qmd-search', 'blueberries'))
            with self.assertRaises(ValueError):
                self.apply('qmd-search', '--index')
            self.guide.unlink()
            (self.source / 'changed.md').write_text('Raspberries instead.')
            self.apply('qmd-update')
            self.assertIn('검색 결과가 없습니다', self.apply('qmd-search', 'blueberries'))
            self.assertIn('changed.md', self.apply('qmd-search', 'raspberries'))
            self.source.rename(self.base / 'moved')
            self.apply('qmd-remove')
            self.assertIsNone(docs.mcp_config(self.folder))
            self.assertFalse(Path(env['INDEX_PATH']).exists())
            self.assertEqual(foreign.read_bytes(), b'other index')
            self.assertEqual((self.base / 'moved/changed.md').read_text(), 'Raspberries instead.')
