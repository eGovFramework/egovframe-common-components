import contextlib
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parent))
import service_center as svc


class ServiceCenter(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()

    def test_process_replacement_and_automatic_service_block_restart(self):
        name = 'tomcat@10'
        args = ['personal','services']
        brew = self.root/'brew'
        brew.touch()
        receipt = self.root/('service-'+name)
        receipt.write_text('123:old')
        with patch.multiple(svc,WEB={name:svc.WEB[name]},PREFIX=self.root), \
             patch.object(svc.w,'BREW',brew),patch.object(svc.studio,'ROOT',self.root), \
             patch.object(svc.studio,'policy',return_value={'java':[name]}), \
             patch.object(svc.studio,'keg',return_value=str(self.root)), \
             patch.object(svc.studio,'identity',return_value='installed'), \
             patch.object(svc.studio,'owns',return_value=True) as owned, \
             patch.object(svc.studio,'service_states',return_value={name:'started'}), \
             patch.object(svc.studio,'process_id',return_value='123:old') as pid, \
             patch.object(svc.studio,'listen',return_value='로컬 사용 중'), \
             patch.object(svc,'auto_start',return_value='등록 파일 없음') as auto, \
             patch.object(svc.w,'package_change',return_value=contextlib.nullcontext()), \
             patch.object(svc.studio,'service') as change:
            action = 'restart-'+name
            plan = svc.main(args+['plan',action])
            self.assertIn('이 Mac',plan['message'])
            pid.return_value = '123:new'
            with self.assertRaises(ValueError):
                svc.main(args+['apply',action,plan['token']])
            receipt.write_text('123:new')
            with self.assertRaises(ValueError):
                svc.main(args+['apply',action,plan['token']])
            auto.return_value = '로그인 등록'
            self.assertFalse(svc.main(args)['rows'][0]['buttons'])
            auto.return_value = '등록 파일 없음'
            owned.return_value = False
            self.assertFalse(svc.main(args)['rows'][0]['buttons'])
            change.assert_not_called()

    def test_port_taken_during_restart_does_not_start(self):
        with patch.object(svc,'auto_start',return_value='등록 파일 없음'), \
             patch.object(svc.studio,'service') as service,patch.object(svc.studio,'owns',return_value=True), \
             patch.object(svc.studio,'process_id',return_value=''),patch.object(svc.studio,'listen',return_value='로컬 사용 중'):
            with self.assertRaises(ValueError):
                svc.change('redis',6379,'123:old','restart')
            service.assert_called_once_with('redis','123:old')

    def test_settings_link_does_not_open_an_unrelated_file(self):
        page = svc.studio.Page('test')
        page.row('title','detail')
        path = self.root/'redis.conf'
        path.write_text('settings')
        svc.file_button(page,'config','설정',path,self.root)
        plan = page.execute('config')
        path.rename(self.root/'other')
        path.symlink_to(self.root/'other')
        with patch.object(svc.w,'run') as run,self.assertRaises(ValueError):
            page.execute('config',plan['token'])
        run.assert_not_called()

    def test_bad_backup_never_supersedes_verified_backup(self):
        files = {svc.ops.FILES[0]:'never display this'}
        good = self.root/'config-20260101-000101-000000.json'
        good.write_text(json.dumps(dict(files=files,checksum=svc.ops.digest(files))))
        bad = self.root/'config-20260302-120000-000000.json'
        bad.write_text(json.dumps(dict(files=files,checksum='damaged')))
        with patch.object(svc.ops,'STATE',self.root):
            self.assertIn('2026-01-01 00:01:01',svc.recent_backup())
            self.assertNotIn('never display',svc.recent_backup())
            good.unlink()
            self.assertIn('없음',svc.recent_backup())

    def test_probe_makes_no_success_claim_from_job_exit_or_path(self):
        job = self.root/'local.backup.plist'
        job.write_bytes(plistlib.dumps(dict(Label=job.stem,ProgramArguments=['private-value'],
                                            StartCalendarInterval=dict(Weekday=0,Hour=3,Minute=0))))
        tm = subprocess.CompletedProcess([],0,b'/Volumes/private-volume/2026-01-01-131415.backup')
        launch = subprocess.CompletedProcess([],0,b'\tstate = not running\n\tlast exit code = 78\n\tenvironment = secret')
        def probe():
            out = io.StringIO()
            with patch.object(sys,'argv',['-','mac']),patch.object(Path,'glob',side_effect=[[job],[]]), \
                 patch.object(subprocess,'run',side_effect=[tm,launch]),contextlib.redirect_stdout(out):
                exec(svc.PROBE,{})
            self.assertNotIn('private',out.getvalue())
            self.assertNotIn('secret',out.getvalue())
            return svc.diagnostics(out.getvalue())
        rows = probe()
        self.assertIn('13:14:15',rows[0]['detail'])
        self.assertIn('일요일 03:00',rows[1]['detail'])
        self.assertIn('78 · 로그 확인 필요',rows[1]['detail'])
        tm.returncode = 1
        launch.stdout = b'last exit code = 0'
        rows = probe()
        self.assertIn('미확인',rows[0]['detail'])
        self.assertIn('종료 0',rows[1]['detail'])

    def test_remote_requires_explicit_probe_and_dedicated_ssh(self):
        with patch.object(svc.token_servers,'target',return_value=None) as target, \
             patch.object(svc.token_servers,'connection',return_value=['ssh','maru-agents']) as connection, \
             patch.object(subprocess,'run') as run:
            with self.assertRaises(ValueError):
                svc.main(['personal','backup','home'])
            with self.assertRaises(ValueError):
                svc.main(['public','backup','apply','home','token'])
            target.assert_not_called()
            with self.assertRaises(ValueError):
                svc.main(['public','backup','home'])
            connection.assert_not_called()
            target.return_value = {'name':'configured'}
            with self.assertRaises(ValueError):
                svc.main(['public','backup','home'])
            run.assert_not_called()

    def test_container_restart_policy_is_not_runtime_status(self):
        with patch.object(svc.studio,'docker',side_effect=['a'*64+'\n'+'b'*64,'/frontend unless-stopped\n/db no']):
            result = svc.restart_policies(self.root)
            self.assertIn('수동 중지 제외: frontend',result)
            self.assertIn('자동 재시작 안 함: db',result)
        with patch.object(svc.studio,'docker',return_value='--context') as docker,self.assertRaises(ValueError):
            svc.restart_policies(self.root)
        self.assertEqual(docker.call_count,1)


if __name__=='__main__':
    unittest.main()
