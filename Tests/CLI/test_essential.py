import subprocess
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

    def test_readiness_reads_crlf_and_unterminated_rows(self):
        for name, spec, data in (
            ('chezmoi-dotfiles', 'docs/maru-v1.tsv', b'file\tREADME.md\r\ndir\tdocs\r\n'),
            ('agent-workbench', 'integrations/maru/v1.tsv', b'dir\tintegrations\nfile\tREADME.md'),
        ):
            root = self.repo(e.DEFAULT / name, e.HTTPS + e.OWNER + '/' + name + '.git')
            (root / spec).parent.mkdir(parents=True)
            (root / spec).write_bytes(data)
            (root / 'README.md').touch()
        output = subprocess.check_output([Path(e.__file__).with_name('maru'), 'readiness'],
                                         env={'HOME':str(self.home)}, text=True)
        self.assertEqual(output.splitlines(), [
            '@chezmoi-dotfiles', 'README.md\t파일 확인', 'docs\t폴더 확인',
            '@agents-workbench', 'integrations\t폴더 확인', 'README.md\t파일 확인'])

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

    def test_partial_commit_push_lists_scope_and_confirms_remote(self):
        path = self.repo(e.DEFAULT / self.name)
        bare = self.home / 'remote'
        e.git(self.home, 'init', '-q', '--bare', bare / (self.name + '.git'))
        real = e.run
        visibility = 'PRIVATE'
        after_push = None

        def run(*args, **options):
            if args[0] == 'gh':
                return visibility if args[1] == 'repo' else 'test'
            if options.get('network'):
                args = (*args[:3], '-c', 'protocol.file.allow=always', '-c',
                        f'url.{bare}/.insteadOf={e.HTTPS}{e.OWNER}/', *args[3:])
            result = real(*args, **options)
            if 'push' in args and after_push:
                after_push()
            return result

        with patch.object(e, 'run', run):
            for name in ('staged', 'both', 'plain'):
                (path / name).write_text('base\n')
            (path / '.gitignore').write_text('out/\n')
            e.git(path, 'add', '.')
            e.git(path, 'commit', '-qm', 'base')
            e.git(path, 'push', 'origin', 'main', network=True)
            e.git(path, 'fetch', 'origin', network=True)
            e.git(path, 'branch', '--set-upstream-to=origin/main')
            tip = e.git(path, 'rev-parse', 'HEAD')

            (path / 'src.py').write_text('x\n')
            e.git(path, 'add', 'src.py')
            e.git(path, 'commit', '-qm', '소스만 커밋')
            for name in ('staged', 'both'):
                (path / name).write_text('staged\n')
            e.git(path, 'add', 'staged', 'both')
            for name in ('both', '.gitignore'):
                (path / name).write_text('out/\nedited\n')
            (path / '.github/workflows').mkdir(parents=True)
            (path / '.github/workflows/한글 ci.yml').write_text('on: push\n')
            (path / 'out').mkdir()
            (path / 'out/app.zip').write_text('artifact')
            other = self.home / 'other copy'
            e.git(path, 'worktree', 'add', '-q', '-b', 'other', other)
            (other / 'other-only').touch()

            item = e.inspect(self.name)
            self.assertEqual((item['staged'], item['unstaged'], item['untracked']),
                             (['M both', 'M staged'], ['M .gitignore', 'M both'], ['".github/workflows/한글 ci.yml"']))
            self.assertIn('push', item['actions'])
            plan = e.review(self.name, 'push')[0]
            sent, kept = plan['summary'].split('푸시에 포함되지 않는 로컬 변경')
            self.assertIn('소스만 커밋', sent)
            self.assertIn('게시할 파일(원격 대비) 1개\n  A src.py', sent)
            for text in ('스테이징 2개', '미스테이징 2개', '미추적 1개', '.github/workflows/한글 ci.yml', '다른 작업 사본 1개'):
                self.assertIn(text, kept)
            for text in ('app.zip', 'other-only'):
                self.assertNotIn(text, plan['summary'])

            (path / 'late').touch()
            with self.assertRaisesRegex(ValueError, '검토 후'):
                e.apply(self.name, 'push', plan['token'])
            (path / 'late').unlink()
            before = e.git(path, 'status', '--porcelain')
            message = e.apply(self.name, 'push', plan['token'])['message']
            head = e.git(path, 'rev-parse', 'HEAD')
            self.assertIn('원격 커밋 일치 · main ' + head[:10], message)
            self.assertIn('커밋하지 않은 파일 4개', message)
            self.assertEqual(e.git(path, 'status', '--porcelain'), before)
            self.assertEqual(e.git(bare / (self.name + '.git'), 'ls-tree', '-r', '--name-only', 'main').splitlines(),
                             ['.gitignore', 'both', 'plain', 'src.py', 'staged'])
            item = e.inspect(self.name)
            self.assertNotIn('push', item['actions'])
            self.assertIn('푸시할 커밋이 없습니다', item['message'])

            # Commit one leftover file: only that file is offered next.
            e.git(path, 'add', '.github')
            e.git(path, 'commit', '-qm', 'CI', '--', '.github')
            plan = e.review(self.name, 'push')[0]
            self.assertIn('게시할 파일(원격 대비) 1개\n  A .github/workflows/한글 ci.yml', plan['summary'])

            def after_push():
                e.git(bare / (self.name + '.git'), 'update-ref', 'refs/heads/main', tip)
            with self.assertRaisesRegex(ValueError, '원격 커밋 일치를 확인하지 못했습니다'):
                e.apply(self.name, 'push', plan['token'])
            after_push = None
            visibility = 'PUBLIC'
            e.git(path, 'update-ref', 'refs/remotes/origin/main', tip)
            with self.assertRaisesRegex(ValueError, '비공개 저장소가 아닙니다'):
                e.review(self.name, 'push')


if __name__ == '__main__':
    unittest.main()
