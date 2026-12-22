import io
import json
import os
from pathlib import Path
from subprocess import CompletedProcess
import tempfile
import unittest
from unittest.mock import patch

import git_accounts as g


class GitAccounts(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        for change in [patch.object(g, 'STORE', self.home/'hosts.json'),
                       patch.dict(os.environ, HOME=str(self.home), GH_TOKEN='inherited', GITLAB_TOKEN='inherited')]:
            change.start()
            self.addCleanup(change.stop)

    def test_registry_is_explicit_and_revalidates_saved_entries(self):
        g.command(['add','Lab.Example.org'])
        g.command(['add','other.example.org'])
        self.assertIn('lab.example.org', g.hosts())
        g.command(['remove','lab.example.org'])
        self.assertEqual(g.hosts(), ['github.com','gitlab.com','other.example.org'])
        for bad in ['-o.example.org','a.example:22','https://example.org','127.0.0.1','git@lab.org',
                    'a..example.org','a.b\n','a.b;exit','a.b/../c','a.b%00','a.b-','github.com']:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                g.command(['add',bad])
        with patch.object(g,'run') as call:
            self.assertEqual(g.token('notregistered.example.org'),'')
            with self.assertRaises(ValueError):
                g.command(['ssh','notregistered.example.org'])
            call.assert_not_called()
        g.STORE.write_text('["lab.example.org", "--help"]')
        with self.assertRaises(ValueError):
            g.hosts()

    def test_bootstrap_does_not_reinstall_an_unlinked_cli(self):
        import workbench as w
        brew = self.home/'bin/brew'
        brew.parent.mkdir()
        brew.touch()
        with patch.multiple(w,BREW=brew,CELLAR=self.home/'Cellar',STATE=self.home/'state'), \
             patch.object(g.shutil,'which',return_value=None), patch.object(g,'run') as run:
            (w.CELLAR/'gh').mkdir(parents=True)
            with self.assertRaises(ValueError):
                g.command(['install-cli','github.com','--approve'])
            with self.assertRaises(ValueError):
                g.command(['install-cli','gitlab.com','--skip'])
            run.assert_not_called()

    def test_maru_ssh_identity_is_bound_to_its_registered_host(self):
        import ssh_manage
        with patch.object(ssh_manage,'SSH',self.home/'.ssh'):
            path = ssh_manage.git_config('gitlab.com')[0]
            path.parent.mkdir(parents=True)
            path.write_text(ssh_manage.git_text('gitlab.com','maru_team'))
            self.assertIn(str(self.home/'.ssh/maru_team'),g.ssh_command('gitlab.com'))
            self.assertNotIn('-i',g.ssh_command('github.com'))
            path.write_text(path.read_text()+'ProxyCommand command\n')
            self.assertNotIn('-i',g.ssh_command('gitlab.com'))

    def test_gitlab_keyring_only_and_no_output_leak(self):
        self.assertNotIn('GITLAB_TOKEN',g.environment())
        self.assertNotIn('GH_TOKEN',g.environment())
        result = CompletedProcess([],0,'','gitlab.com\n  ✓ Logged in to gitlab.com as sam (keyring)\n  ✓ Token found in operating system keyring: glpat-private\n')
        with patch.object(g,'run',return_value=result), patch.object(g,'request',side_effect=[{'username':'sam'}, ValueError('목록 권한 없음')]):
            self.assertEqual(g.token('gitlab.com'),'glpat-private')
            info = g.command(['status','gitlab.com'])
            self.assertEqual(info['active'],'sam')
            self.assertEqual(info['access'],'목록 권한 없음')
            self.assertNotIn('glpat-',json.dumps(info))
            result.stderr = result.stderr.replace('operating system keyring','configuration file (plaintext)')
            self.assertEqual(g.token('gitlab.com'),'')

    def test_inactive_or_wrong_host_secret_not_used(self):
        rows = [{'active':False, 'login':'sam', 'tokenSource':'keyring', 'token':'wrong'},
                {'active':True, 'login':'ann', 'tokenSource':'keyring', 'token':'private'}]
        result = CompletedProcess([],0,json.dumps({'hosts':{'github.com':rows}}),'')
        with patch.object(g,'run',return_value=result) as call:
            self.assertEqual(g.token('github.com'),'private')
            with self.assertRaises(ValueError):
                g.command(['switch','github.com','unknown'])
            self.assertNotIn('switch',call.call_args.args)

    def test_ssh_grant_refuses_switched_account_or_gitlab(self):
        with patch.object(g.sys.stdin,'isatty',return_value=True), patch.object(g,'credentials',return_value=(['sam','ann'],'ann','private')), patch.object(g.os,'execvpe') as launch:
            for host in ('github.com','gitlab.com'):
                with self.assertRaises(ValueError):
                    g.command(['grant-ssh',host,'sam'])
            launch.assert_not_called()

    def test_redirect_and_error_body_not_forwarded(self):
        with patch.object(g,'token',return_value='private'), patch.object(g.http.client,'HTTPSConnection') as connect:
            response = connect.return_value.getresponse.return_value
            response.status = 302
            with self.assertRaisesRegex(ValueError, '302'):
                g.api('gitlab.com','user/keys')
            self.assertEqual(connect.call_count,1)
            response.read.assert_not_called()

    def test_identity_is_separate_and_only_managed_config_is_writable(self):
        import portfolio
        checkout = self.home/'project'
        config = checkout/'.git/config'
        config.parent.mkdir(parents=True)
        config.write_text('[include]\n path = ../other\n')
        (checkout/'other').write_text('[user]\n name = included\n')
        def save(path, key, value):
            with patch.object(g.sys,'stdin',io.StringIO(value)):
                return g.command(['set',str(path),key])
        with patch.object(portfolio,'candidates',side_effect=lambda groups: [('personal',checkout)]):
            self.assertEqual(save('', 'name', '전역')['name'],'전역')
            self.assertEqual(save(checkout, 'name', '개인')['name'],'개인')
            save(checkout, 'email','me@example.org')
            info = g.command(['inherit',str(checkout),'name'])
            self.assertEqual(info,{'name':'','email':'me@example.org'})
            self.assertEqual(g.command(['author',''])['name'],'전역')
            with self.assertRaises(ValueError):
                save(checkout,'name','bad\n[user]')
            with self.assertRaises(ValueError):
                save(self.home,'name','not managed')
            config.unlink()
            config.symlink_to(self.home/'.gitconfig')
            with self.assertRaises(ValueError):
                save(checkout,'name','symlink')
            self.assertEqual(g.command(['author',''])['name'],'전역')
