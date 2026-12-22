import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import essential as e


class EssentialTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        settings = patch.multiple(e, HOME=self.home, DEFAULT=self.home / 'Developer/personal', ROOT=self.home / 'state')
        settings.start()
        self.addCleanup(settings.stop)
        self.name = 'maru-workbench'
        self.url = e.HTTPS + e.OWNER + '/' + self.name + '.git'

    def repo(self, path, url=None):
        path.mkdir(parents=True)
        e.git(path, 'init', '-q', '-b', 'main')
        e.git(path, 'remote', 'add', 'origin', url or self.url)
        e.git(path, 'config', 'user.name', 'Sample')
        e.git(path, 'config', 'user.email', 'sample@example.invalid')
        e.git(path, 'commit', '-qm', 'first', '--allow-empty')
        return path

    def test_missing_saved_path_is_not_silently_redirected(self):
        path = self.home / '선택한 경로'
        e.save(self.name, path)
        other = self.repo(e.DEFAULT / self.name)
        item = e.inspect(self.name)
        self.assertEqual((item['status'], item['path'], item['alternatives']), ('missing', str(path), [str(other)]))
        with patch.object(e, 'access', return_value=(self.url, 'test', 'a'*40)):
            plan, target, *_ = e.review(self.name, 'clone')
            self.assertEqual(target, path)
            path.mkdir()
            (path / 'mine').write_text('mine')
            with self.assertRaises(ValueError):
                e.apply(self.name, 'clone', plan['token'])
            self.assertEqual((path / 'mine').read_text(), 'mine')
        plan = e.review(self.name, 'adopt', str(other))[0]
        e.apply(self.name, 'adopt', plan['token'], str(other))
        self.assertEqual(e.connected(self.name), other)

    def test_alias_custom_base_and_symlinks(self):
        base = self.home / 'custom'
        plan = e.review('base', 'set', str(base))[0]
        e.apply('base', 'set', plan['token'], str(base))
        repo = self.repo(base / 'agents-workbench', e.SSH + e.OWNER + '/agent-workbench.git')
        self.assertEqual(e.connected('agents-workbench'), repo)
        with self.assertRaises(ValueError):
            e.clone_target(self.name, base / 'agent-workbench')
        linked = self.home / 'link'
        linked.symlink_to(base)
        with self.assertRaises(ValueError):
            e.review('agents-workbench', 'adopt', str(linked / repo.name))
        with self.assertRaises(ValueError):
            e.clone_target(self.name, linked / self.name)

    def test_legacy_saved_path_and_collision(self):
        path = self.home / '사용자 경로'
        e.ROOT.mkdir()
        (e.ROOT / 'agent-workbench.path').write_text(str(path) + '\n')
        self.assertEqual(e.inspect('agents-workbench')['path'], str(path))
        with self.assertRaises(ValueError):
            e.clone_target(self.name, path)
        default = e.DEFAULT / self.name
        default.mkdir(parents=True)
        other = self.repo(self.home / self.name)
        item = e.inspect(self.name)
        self.assertEqual((item['status'], item['alternatives']), ('conflict', [str(other)]))

    def test_untrusted_push_and_filter_are_blocked(self):
        path = self.repo(e.DEFAULT / self.name)
        e.git(path, 'remote', 'set-url', '--push', 'origin', 'https://github.com/other/project.git')
        self.assertEqual(e.inspect(self.name)['status'], 'conflict')
        e.git(path, 'config', '--unset', 'remote.origin.pushurl')
        e.git(path, 'config', 'filter.bad.clean', 'touch ran')
        (path / '.gitattributes').write_text('* filter=bad\n')
        self.assertIsNone(e.connected(self.name))
        self.assertFalse((path / 'ran').exists())

    def test_reviewed_fast_forward_and_divergence(self):
        path = self.repo(self.home / 'custom')
        e.save(self.name, path)
        first = e.git(path, 'rev-parse', 'HEAD')
        e.git(path, 'commit', '--allow-empty', '-qm', 'next')
        second = e.git(path, 'rev-parse', 'HEAD')
        e.git(path, 'update-ref', 'refs/remotes/origin/main', second)
        e.git(path, 'branch', '--set-upstream-to=origin/main')
        e.git(path, 'reset', '--soft', first)
        with patch.object(e, 'access', return_value=(self.url, 'test', second)):
            plan = e.review(self.name, 'pull')[0]
            (path / 'new').touch()
            with self.assertRaises(ValueError):
                e.apply(self.name, 'pull', plan['token'])
            (path / 'new').unlink()
            e.apply(self.name, 'pull', plan['token'])
        self.assertEqual(e.git(path, 'rev-parse', 'HEAD'), second)
        e.git(path, 'reset', '--soft', first)
        e.git(path, 'commit', '--allow-empty', '-qm', 'local')
        item = e.inspect(self.name)
        self.assertEqual((item['ahead'], item['behind']), (1, 1))
        self.assertFalse({'pull', 'push'}.intersection(item['actions']))


if __name__ == '__main__':
    unittest.main()
