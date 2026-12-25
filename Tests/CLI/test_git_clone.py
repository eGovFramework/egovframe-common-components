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

    def test_classification_follows_origin_without_moving_files_or_granting_personal_access(self):
        p = c.portfolio
        c.git(self.repo,'remote','add','origin','git@example.org:group/repo.git')
        p.remember_category('example.org','group/repo','public')
        self.assertEqual(c.plan(self.data)['path'],str(self.home/'Developer/public/repo'))
        self.assertEqual(p.category(self.repo,'personal'),'public')
        self.assertFalse(p.personal_project(self.repo))
        with patch.object(p.runtime,'current',return_value={}):
            row = p.inventory(p.GROUPS)['projects'][0]
        self.assertEqual((row['group'],row['path'],row['id']),('public',str(self.repo),'personal/local'))
        p.remember_category('example.org','group/repo','si')
        self.assertEqual(c.plan(self.data)['path'],str(self.home/'Developer/si/repo'))
        self.assertFalse(p.personal_project(self.repo))
        c.git(self.repo,'remote','set-url','origin','https://elsewhere.org/group/repo.git')
        self.assertTrue(p.personal_project(self.repo))
        self.assertTrue(self.repo.is_dir())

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

    def test_reviewed_branch_and_annotated_tag_with_same_name(self):
        run = c.git
        def author(*args):
            run(self.repo,'-c','user.name=Test','-c','user.email=test@example.invalid',*args)
        def commit(text):
            (self.repo/'sample').write_text(text)
            run(self.repo,'add','sample')
            author('commit','-m',text)
            return run(self.repo,'rev-parse','HEAD').stdout.strip()
        tagged = commit('tag')
        author('tag','-a','release','-m','version')
        tip = commit('branch')
        run(self.repo,'branch','release')
        def local_transport(cwd,*args,**kwargs):
            if args[0]=='remote':
                args = (*args[:-1],self.repo.as_uri())
            if args[0]=='fetch':
                kwargs['scheme'] = 'file'
            return run(cwd,*args,**kwargs)
        def checkout(kind,sha,shallow,name):
            dest = self.home/'Developer/si'/name
            data = dict(self.data,branch='release',kind=kind,sha=sha,name=name,shallow=shallow,confirmed=str(dest))
            with patch.object(c,'git',local_transport):
                return Path(c.clone(data)['path'])
        for shallow in (True,False):
            for kind,sha in (('branch',tip),('tag',tagged)):
                with self.subTest(kind=kind,shallow=shallow):
                    dest = checkout(kind,sha,shallow,kind+str(shallow))
                    self.assertEqual((dest/'sample').read_text(),kind)
                    self.assertEqual(run(dest,'rev-parse','HEAD').stdout.strip(),sha)
                    if kind=='branch':
                        self.assertEqual(run(dest,'rev-parse','--symbolic-full-name','@{u}').stdout.strip(),
                                         'refs/remotes/origin/release')
                    else:
                        self.assertNotEqual(run(dest,'symbolic-ref','-q','HEAD',check=False).returncode,0)
        run(self.repo,'branch','-f','release',tagged)
        author('tag','-f','release',tip)
        for kind,sha in (('branch',tip),('tag',tagged)):
            with self.assertRaisesRegex(ValueError,'변경'):
                checkout(kind,sha,True,'changed')
            self.assertFalse((self.home/'Developer/si/changed').exists())
        run(self.repo,'tag','-d','release')
        with self.assertRaisesRegex(ValueError,'새로고침'):
            checkout('tag',tagged,False,'missing')

    def test_incomplete_pin_cannot_fall_back_to_manual_clone(self):
        for pin in (dict(sha='a'*40),dict(kind='branch'),dict(kind='tag',sha='HEAD'),
                    dict(kind='other',sha='a'*40),dict(kind='tag',sha='a'*40,branch='')):
            with self.assertRaises(ValueError):
                c.plan(dict(self.data,**pin))

    def test_publish_does_not_replace_empty_directory(self):
        dest = self.home/'occupied'
        dest.mkdir()
        with self.assertRaises(ValueError):
            c.publish(self.repo,dest)
        self.assertFalse((dest/'.git').exists())
        dest.rmdir()
        c.publish(self.repo,dest)
        self.assertTrue((dest/'.git').is_dir())
