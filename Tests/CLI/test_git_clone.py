import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import git_clone as c


class GitClone(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        for item in [patch.object(c,'HOME',self.home),patch.object(c.portfolio.w,'HOME',self.home),
                     patch('essential.connected',return_value=None),
                     patch.object(c.studio,'policy',return_value={'projects':['personal','si','public']})]:
            item.start()
            self.addCleanup(item.stop)
        self.repo = self.home/'Developer/personal/local'
        self.repo.mkdir(parents=True)
        c.git(self.repo,'init','--template=','-b','main')
        self.data = dict(url='https://example.org/group/repo.git',custom='',name='',branch='feature/login',
                         group='si',shallow=True,modules=True,helper='')

    def test_origin_identity(self):
        c.git(self.repo,'remote','add','origin','git@example.org:group/repo.git')
        self.assertEqual(c.existing(self.data['url']),str(self.repo))
        self.assertEqual(c.existing('https://elsewhere.org/group/repo.git'),'')
        self.assertEqual(c.existing('https://example.org/another/repo.git'),'')

    def test_transport_and_destination(self):
        for url in ('/etc','file:///a/b','git://site/a/b','ext::cmd','https://user:secret@example.org/a/b',
                    'https://example.org/a/b?token=x','ssh://root@example.org/a/b','git@host:../path',
                    'https://example.org/a/%2e%2e/b','https://example.org/a/b\n'):
            with self.assertRaises(ValueError):
                c.remote(url)
        (self.repo.parent/'broken').symlink_to(self.home/'missing')
        for changes in (dict(group='personal',name='broken'),dict(group='personal',name='local'),
                        dict(custom=str(self.repo.parent)),dict(name='../other'),dict(branch='-b')):
            with self.assertRaises(ValueError):
                c.plan(dict(self.data,**changes))
        self.assertEqual(c.plan(self.data)['path'],str(self.home/'Developer/si/repo'))

    def test_submodule_redirects_and_symlinks(self):
        origin = c.remote(self.data['url'])
        file = self.repo/'.gitmodules'
        def write(value):
            file.write_text('[submodule "lib"]\npath = lib\nurl = '+value+'\n')
        for url in ('file:///tmp/x','https://other.org/a/b','git@example.org:a/b','../../new/repo',
                    '../lib\nupdate = !cmd','../lib\nurl = https://example.org/x/y'):
            write(url)
            with self.assertRaises(ValueError):
                c.modules(self.repo,origin)
        write('../lib.git')
        self.assertEqual(c.modules(self.repo,origin),['lib'])
        (self.repo/'lib').symlink_to(self.home)
        with self.assertRaises(ValueError):
            c.modules(self.repo,origin)

    def test_lfs_index(self):
        self.assertFalse(c.uses_lfs(self.repo))
        (self.repo/'assets').mkdir()
        (self.repo/'assets/.gitattributes').write_text('*.zip filter=lfs diff=lfs -text\n')
        c.git(self.repo,'add','assets/.gitattributes')
        self.assertTrue(c.uses_lfs(self.repo))

    def test_isolated_checkout_never_uses_global_hooks_or_filters(self):
        marker = self.home/'ran'
        hook = self.home/'post-checkout'
        hook.write_text('#!/bin/sh\\ntouch '+str(marker)+'\\n')
        hook.chmod(0o700)
        config = self.home/'.gitconfig'
        config.write_text('[core]\\n hooksPath = '+str(self.home)+'\\n[filter \"example\"]\\n smudge = touch '+str(marker)+'; cat\\n')
        (self.repo/'.gitattributes').write_text('sample filter=example\\n')
        (self.repo/'sample').write_text('original')
        c.git(self.repo,'add','.')
        c.git(self.repo,'-c','user.name=Test','-c','user.email=test@example.invalid','commit','-m','first')
        outside = self.home/'outside'
        outside.mkdir()
        data = dict(self.data,branch='main',custom=str(outside),confirmed=str(outside/'repo'))
        run = c.git

        def local_transport(cwd,*args,**kwargs):
            if args[0]=='clone':
                args = (*args[:-2],self.repo.as_uri(),args[-1])
                kwargs['scheme'] = 'file'
            return run(cwd,*args,**kwargs)

        with patch.object(c,'git',local_transport),patch.dict('os.environ',GIT_CONFIG_GLOBAL=str(config)):
            dest = Path(c.clone(data)['path'])
        self.assertEqual((dest/'sample').read_text(),'original')
        self.assertFalse(marker.exists())
        self.assertEqual(c.portfolio.project_group(dest),'si')
        self.assertEqual(list(c.portfolio.candidates(['si'])),[('si',dest)])
        with self.assertRaises(ValueError):
            c.clone(data)

    def test_publish_does_not_replace_empty_directory(self):
        dest = self.home/'occupied'
        dest.mkdir()
        with self.assertRaises(ValueError):
            c.publish(self.repo,dest)
        self.assertFalse((dest/'.git').exists())
        dest.rmdir()
        c.publish(self.repo,dest)
        self.assertTrue((dest/'.git').is_dir())
