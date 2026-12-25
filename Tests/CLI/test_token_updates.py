import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import token_runtime as worker


class RemoteUpdates(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home=Path(tmp.name).resolve()
        self.root=self.home/'.local/share/maru-tools'
        self.bin=self.root/'bin'
        self.bin.mkdir(parents=True)
        self.replace(worker,'HOME',self.home)
        self.replace(worker,'ROOT',self.root)
        self.replace(worker,'BIN',self.bin)
        self.replace(worker.platform,'system',return_value='Darwin')
        self.replace(worker.platform,'machine',return_value='arm64')
        self.replace(worker,'_services',return_value=['상태 정상']*5)
        self.replace(worker,'executable',side_effect=lambda key: self.bin/key if (self.bin/key).is_file() else None)
        run=worker.run
        self.replace(worker,'run',side_effect=lambda *args,**kw: 'agents' if args[0]=='/usr/bin/id' else run(*args,**kw))
        self.download=self.replace(worker,'download',side_effect=self.package)

    def replace(self,*args,**kw):
        p=patch.object(*args,**kw)
        self.addCleanup(p.stop)
        return p.start()

    def script(self,path,body):
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text('#!/bin/sh\n'+body+'\n')
        path.chmod(0o700)

    def managed(self,key,version):
        old=self.root/(key+'-'+version)/key
        self.script(old,'echo '+version)
        (self.bin/key).symlink_to(Path('..')/old.parent.name/key)
        return old

    def package(self,key,path):
        self.assertIn(key,('omp','codegraph'))
        self.script(path,'echo '+worker.VERSIONS[key])

    def node(self,version):
        self.script(self.root/'node/bin/node','echo '+version)
        self.script(self.root/'node/bin/npm','''set -e
mkdir -p "$3/node_modules/.bin"
for source do :; done
cp "$source" "$3/node_modules/.bin/codegraph"''')

    def update(self,before):
        return worker.server('home',True,before['revision'],update=True)

    def test_only_managed_older_eligible_no_profile_changes_or_missing_installs(self):
        self.managed('qmd','99.0.0')
        self.managed('context-mode',worker.VERSIONS['context-mode'])
        external=self.home/'outside/codegraph'
        self.script(external,'echo 1.0.0')
        (self.bin/'codegraph').symlink_to(external)
        old=self.managed('omp','19.8.9')
        profile=self.home/'.omp/profiles/maru-home/agent/mcp.json'
        profile.parent.mkdir(parents=True)
        profile.write_text('{"custom":true}')
        before=worker.server('home',False)
        self.assertEqual(before['updates'],{'omp':worker.VERSIONS['omp']})
        self.assertNotIn(str(self.home),json.dumps(before['updates']))
        after=self.update(before)
        self.assertEqual(after['outcome'],'updated')
        self.assertEqual(after['updates'],{})
        self.assertEqual(after['versions'],dict(before['versions'],omp=worker.VERSIONS['omp']))
        self.assertEqual((self.bin/'codegraph').readlink(),external)
        self.assertEqual(profile.read_text(),'{"custom":true}')
        self.assertEqual(worker.version(old),'19.8.9')
        self.assertFalse((self.bin/'rtk').exists())
        self.assertEqual(self.update(before)['outcome'],'stale')
        self.download.assert_called_once()

    def test_restore_never_upgrades_and_changed_target_or_link_invalidates_update(self):
        for key in worker.ROLES['home']:
            self.managed(key,'19.8.9' if key=='omp' else worker.VERSIONS[key])
        before=worker.server('home',False)
        restored=worker.server('home',True,before['revision'])
        self.assertEqual(restored['outcome'],'restored')
        self.assertEqual(restored['updates'],before['updates'])
        with patch.dict(worker.VERSIONS,omp='20.0.0'):
            self.assertEqual(self.update(restored)['outcome'],'stale')
        link=self.bin/'omp'
        saved=link.rename(self.home/'saved')
        link.symlink_to(saved.readlink())
        self.assertEqual(self.update(restored)['outcome'],'stale')
        self.download.assert_not_called()

    def test_parallel_upgrade_preserves_user_commands_and_requires_profile_review(self):
        user=self.home/'.local/bin'
        self.script(user/'omp','echo 19.3.0')
        original=self.home/'.local/share/codegraph-1.6.5/bin/codegraph'
        self.script(original,'echo 1.6.5')
        (user/'codegraph').symlink_to(original)
        self.node(worker.VERSIONS['node'])
        for name in ('rtk','context-mode','qmd'):
            self.managed(name,worker.VERSIONS[name])
        def command(name):
            return self.bin/name if (self.bin/name).is_file() else user/name
        with patch.object(worker,'executable',side_effect=command):
            worker.home_profile({k:command(k) for k in worker.ROLES['home']})
            profile=self.home/'.omp/profiles/maru-home/agent/mcp.json'
            content=profile.read_bytes()
            before=worker.server('home',False)
            self.assertCountEqual(before['parallel'],['codegraph','omp'])
            after=self.update(before)
            self.assertEqual(after['outcome'],'updated')
            self.assertEqual(worker.version(user/'omp'),'19.3.0')
            self.assertEqual((user/'codegraph').readlink(),original)
            self.assertEqual(worker.version(original),'1.6.5')
            self.assertEqual(profile.read_bytes(),content)
            self.assertEqual(after['profile'],'legacy')
            self.assertFalse(after['updates'])
            self.assertEqual(worker.server('home',True,after['revision'])['profile'],'ready')
            self.assertEqual(json.loads(profile.read_text())['mcpServers']['codegraph']['command'],str(self.bin/'codegraph'))

    def test_node_and_existing_slot_are_not_replaced(self):
        self.managed('codegraph','1.5.0')
        self.managed('omp','19.8.9')
        slot=self.root/('omp-'+worker.VERSIONS['omp'])
        slot.mkdir()
        self.assertEqual(worker.server('home',False)['updates'],{})
        self.node(worker.VERSIONS['node'])
        before=worker.server('home',False)
        self.assertEqual(before['updates'],{'codegraph':worker.VERSIONS['codegraph']})
        self.node('1.0.0')
        stale=self.update(before)
        self.assertEqual(stale['outcome'],'stale')
        self.assertEqual(stale['node'],'protected')
        self.assertEqual(stale['updates'],{})
        self.assertEqual(self.update(stale)['outcome'],'failed')
        self.assertTrue(slot.is_dir())
        self.download.assert_not_called()

    def test_failed_link_verification_rolls_back_and_retry_only_updates_remainder(self):
        self.managed('codegraph','1.5.0')
        old=self.managed('omp','19.8.9')
        self.node(worker.VERSIONS['node'])
        def download(key,path):
            if key=='omp':
                self.script(path,'case "$0" in */bin/omp) exit 1;; esac\necho '+worker.VERSIONS[key])
            else:
                self.package(key,path)
        self.download.side_effect=download
        partial=self.update(worker.server('home',False))
        self.assertEqual(partial['outcome'],'partial')
        self.assertEqual(partial['versions']['codegraph'],worker.VERSIONS['codegraph'])
        self.assertEqual(partial['updates'],{'omp':worker.VERSIONS['omp']})
        self.assertEqual((self.bin/'omp').resolve(),old)
        self.assertFalse((self.root/('omp-'+worker.VERSIONS['omp'])).exists())
        self.download.side_effect=self.package
        retry=self.update(partial)
        self.assertEqual(retry['outcome'],'updated')
        self.assertEqual(retry['updates'],{})
        self.assertEqual([c.args[0] for c in self.download.call_args_list],['codegraph','omp','omp'])
        self.assertFalse((self.home/'.omp').exists())

    def test_link_replacement_during_download_survives_cleanup(self):
        self.managed('omp','19.8.9')
        link=self.bin/'omp'
        external=self.home/'outside/omp'
        self.script(external,'echo 1.0.0')
        def download(key,path):
            self.package(key,path)
            link.unlink()
            link.symlink_to(external)
        self.download.side_effect=download
        result=self.update(worker.server('home',False))
        self.assertEqual(result['outcome'],'failed')
        self.assertEqual(link.readlink(),external)
        self.assertFalse((self.root/('omp-'+worker.VERSIONS['omp'])).exists())
