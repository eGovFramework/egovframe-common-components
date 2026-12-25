import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import studio
import token_runtime as worker
import token_servers as servers


class RemoteToolPlans(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        (self.root/'config').write_text('Host maru-brain\n  User cortex\n')
        self.replace(servers.w, 'STATE', self.root)
        self.replace(servers.ssh, 'SSH', self.root)
        self.replace(servers, 'TARGETS', self.root/'targets.json')
        self.policy = self.replace(servers.local_ai, 'require_online')
        self.connect = self.replace(servers, 'connection', return_value=['ssh'])
        self.local = self.replace(worker, 'tool_versions', return_value={'rtk':'1.0.0'})
        self.run = self.replace(subprocess, 'run')
        self.respond(None)

    def replace(self, *args, **kwargs):
        p = patch.object(*args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def respond(self, version, outcome='checked', updates=None):
        data = dict(versions={'rtk':version}, updates=updates or {}, parallel=[], profile=None, node=None, revision='a'*64,
                    services=[True]*5, outcome=outcome, extra='ignored private output')
        self.run.return_value = subprocess.CompletedProcess([], 0, json.dumps(data).encode(), b'')

    def panel(self):
        page = studio.Page('tokens')
        servers.panel(page)
        return page

    def approve(self, key):
        token = self.panel().execute(key)['token']
        return self.panel().execute(key, token)['message']

    def test_entry_plan_cancel_and_local_comparison(self):
        page = self.panel()
        self.assertEqual(set(page.actions), {'brain-check'})
        self.assertIn('미등록', page.rows[1]['status'])
        self.assertFalse(any(row['warning'] or row['ready'] for row in page.rows))
        self.assertNotIn('maru-brain', page.execute('brain-check')['message'])
        self.assertNotIn('maru-agents', json.dumps(page.rows))
        self.connect.assert_not_called()
        self.local.assert_not_called()
        self.assertEqual({p.name for p in self.root.iterdir()}, {'config'})
        self.approve('brain-check')
        plan = self.panel().execute('brain-setup')['message']
        for expected in ('원격 추론','이 Mac 1.0.0','원격 미설치',worker.VERSIONS['rtk'],'서버 전체 백업'):
            self.assertIn(expected, plan)
        self.run.assert_called_once()
        self.assertNotIn('ignored private output', servers._cache('brain').read_text())

    def test_update_requires_worker_ownership_and_verifies_pinned_version(self):
        target = worker.VERSIONS['rtk']
        self.respond('1.0.0')
        self.approve('brain-check')
        self.assertNotIn('brain-update', self.panel().actions)
        self.respond('1.0.0', updates={'rtk':target})
        self.approve('brain-check')
        page = self.panel()
        self.assertNotIn('brain-setup', page.actions)
        preview = page.execute('brain-update')
        self.assertIn('1.0.0 → '+target, preview['message'])
        self.assertEqual(self.run.call_count, 2)
        with patch.object(servers.time, 'time', return_value=page.rows[0]['checked']+servers.MAX_AGE):
            self.assertNotIn('brain-update', self.panel().actions)
        self.respond(target, 'updated')
        self.assertIn('업데이트 후 재확인', self.approve('brain-update'))
        self.assertEqual(self.run.call_args.args[0][-2:], ['update','a'*64])
        self.assertNotIn('brain-update', self.panel().actions)
        with self.assertRaises(ValueError):
            self.panel().execute('brain-update',preview['token'])

    def test_untrusted_target_or_unverified_success_blocks_repeat(self):
        self.respond('1.0.0', updates={'rtk':'99.0.0'})
        self.assertIn('실패',self.approve('brain-check'))
        self.assertNotIn('brain-update',self.panel().actions)
        self.respond('1.0.0', updates={'rtk':worker.VERSIONS['rtk']})
        self.approve('brain-check')
        self.respond('1.0.0','updated')
        self.assertIn('불확실',self.approve('brain-update'))
        self.assertNotIn('brain-update', self.panel().actions)

    def test_offline_and_expired_keep_last_result_without_actions(self):
        self.approve('brain-check')
        checked = self.panel().rows[0]['checked']
        self.policy.side_effect = ValueError('기기 오프라인 모드입니다.')
        page = self.panel()
        self.assertFalse(page.actions)
        self.assertEqual(page.rows[0]['checked'], checked)
        self.assertIn('오프라인', page.rows[0]['status'])
        self.assertFalse(page.rows[0]['ready'])
        self.assertIn('원격 미설치', page.rows[0]['detail'])
        self.policy.side_effect = None
        with patch.object(servers.time, 'time', return_value=checked+servers.MAX_AGE):
            self.assertNotIn('brain-setup', self.panel().actions)
        self.run.assert_called_once()

    def test_lost_reply_requires_check_and_never_replays_success(self):
        self.approve('brain-check')
        old = self.panel().execute('brain-setup')['token']
        self.run.side_effect = subprocess.TimeoutExpired('ssh', 5)
        self.assertIn('불확실', self.approve('brain-setup'))
        self.assertNotIn('brain-setup', self.panel().actions)
        self.run.side_effect = None
        self.respond(worker.VERSIONS['rtk'])
        self.approve('brain-check')
        with self.assertRaises(ValueError):
            self.panel().execute('brain-setup', old)
        self.assertNotIn('brain-setup', self.panel().actions)
        self.assertEqual([c.args[0][-1] for c in self.run.call_args_list], ['inspect', 'a'*64, 'inspect'])

    def test_changed_registration_and_local_state_invalidate_plan(self):
        self.approve('brain-check')
        old = self.panel().execute('brain-setup')['token']
        self.local.return_value = {'rtk':'2.0.0'}
        self.assertIn('실행하지 않았습니다', self.panel().execute('brain-setup', old)['message'])
        self.run.assert_called_once()
        self.approve('brain-check')
        token = self.panel().execute('brain-setup')['token']
        (self.root/'config').write_text('Host maru-brain\n  HostName another\n')
        with self.assertRaises(ValueError):
            self.panel().execute('brain-setup', token)
        self.assertIsNone(self.panel().rows[0]['checked'])

    def test_bad_reply_and_unreadable_cache_do_not_enable_restore(self):
        servers._cache('brain').write_text('{')
        self.assertIn('brain-check', self.panel().actions)
        self.respond('not a version')
        self.assertIn('실패', self.approve('brain-check'))
        self.assertNotIn('brain-setup', self.panel().actions)

    def test_worker_rechecks_on_target_before_install(self):
        self.replace(worker, 'HOME', self.root)
        self.replace(worker.os, 'getuid', return_value=501)
        self.replace(worker, 'run', return_value='cortex')
        self.replace(worker, '_services', return_value=['상태 정상']*5)
        self.replace(worker, 'executable', return_value=None)
        self.replace(worker, 'ROOT', self.root/'tools')
        self.replace(worker, 'BIN', self.root/'tools/bin')
        self.local.return_value = {'rtk':None}
        install = self.replace(worker, 'install')
        result = worker.server('brain', True, 'b'*64)
        self.assertEqual(result['outcome'], 'stale')
        install.assert_not_called()

    def test_partial_restore_skips_installed_tools(self):
        names = worker.ROLES['home']
        state = dict(versions={k:'1.0.0' if k=='rtk' else None for k in names}, profile='missing', node='missing')
        self.replace(worker, 'executable', side_effect=lambda key: self.root/key if key=='rtk' else None)
        install = self.replace(worker, 'install', side_effect=lambda key, **kwargs: self.root/key)
        self.replace(worker, '_profile_state', return_value='missing')
        self.replace(worker, 'home_profile')
        worker._restore('home', state)
        self.assertEqual([c.args[0] for c in install.call_args_list], list(names[1:]))
