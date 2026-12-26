import importlib.util
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

SOURCE = Path(__file__).resolve().parents[2] / 'Sources/CLI/device_desk.py'
spec = importlib.util.spec_from_file_location('device_desk', SOURCE)
desk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desk)


class NamesAndShares(unittest.TestCase):
    def setUp(self):
        self.original = dict(ComputerName='한글 Mac', LocalHostName='desk', HostName='')
        self.request = dict(action='rename', before=self.original, field='HostName', value='work.example.org')

    def test_rejects_invalid_dns_but_preserves_korean_display_name(self):
        desk.valid_name('ComputerName', '한글 이름')
        for field, name in [('HostName', 'a..b'), ('HostName', 'a.' + 'b' * 64), ('HostName', '1.2.3.4'),
                            ('HostName', '한글'), ('LocalHostName', 'desk.local'), ('LocalHostName', '-a'),
                            ('LocalHostName', 'desk_2'), ('ComputerName', 'a\nb'), ('Unknown', 'x')]:
            with self.subTest(name=name), self.assertRaises(desk.Denied):
                desk.valid_name(field, name)

    def test_restore_unset_hostname_without_touching_other_names(self):
        changed = dict(self.original, HostName='work.example.org')
        with patch.object(desk, 'managed', return_value={}), patch.object(desk, 'admin') as admin, \
                patch.object(desk, 'names', side_effect=[self.original, changed, changed, self.original]):
            inverse = desk.rename(self.request)['inverse']
            desk.rename(inverse)
            self.assertEqual([call.args[0] for call in admin.call_args_list], [
                [desk.SC, '--set', 'HostName', 'work.example.org'], [desk.SC, '--set', 'HostName', '']])

    def test_followup_recovery_only_for_names_still_changed_by_os(self):
        changed = dict(self.original, ComputerName='새 이름', LocalHostName='new-desk')
        partial = dict(changed, ComputerName=self.original['ComputerName'])
        with tempfile.TemporaryDirectory() as tmp, patch.object(desk, 'ROOT', Path(tmp)), \
                patch.object(desk, 'snapshot', return_value={}), patch.object(desk, 'admin') as admin, \
                patch.object(desk, 'resolve', return_value=[]), patch.object(desk, 'managed', return_value={}), \
                patch.object(desk, 'names', side_effect=[self.original, changed, changed, partial, partial, self.original]):
            desk.change(dict(self.request, field='ComputerName', value='새 이름'))
            log = Path(tmp) / 'changes.json'
            for field in ('ComputerName', 'LocalHostName'):
                entry = desk.latest_change(json.loads(log.read_text()))
                self.assertEqual(entry['inverse']['field'], field)
                desk.change(dict(action='restore', id=entry['id']))
            self.assertIsNone(desk.latest_change(json.loads(log.read_text())))
            self.assertEqual([x.args[0][2:] for x in admin.call_args_list],
                             [['ComputerName', '새 이름'], ['ComputerName', '한글 Mac'], ['LocalHostName', 'desk']])

    def test_stale_policy_collision_and_cancel_do_not_retry(self):
        with patch.object(desk, 'admin', side_effect=desk.Denied('취소')) as admin, \
                patch.object(desk, 'names', return_value=self.original), patch.object(desk, 'resolve', return_value=['10.0.0.1']), \
                patch.object(desk, 'managed', return_value={'allowDeviceNameModification': False}) as policy:
            with self.assertRaises(desk.Denied):
                desk.rename(self.request)
            policy.return_value = {}
            with self.assertRaises(desk.Denied):
                desk.rename(dict(self.request, field='LocalHostName', value='elsewhere'))
            with self.assertRaises(desk.Denied):
                desk.rename(dict(self.request, before=dict(self.original, ComputerName='new')))
            admin.assert_not_called()
            with self.assertRaisesRegex(desk.Denied, '취소'):
                desk.rename(self.request)
            admin.assert_called_once()

    def test_unshare_preserves_files_and_requires_local_recovery_and_attached_folder(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, SSH_CONNECTION=''), \
                patch.object(desk, 'managed', return_value={}), patch.object(desk, 'admin') as admin:
            path = Path(tmp).resolve()
            document = path / 'file.txt'
            document.write_text('keep')
            info = desk.acl(str(path))
            prior = dict(name='desk', path=str(path), readOnly=True, guest=False, shared=True, sealed=True, acl=info)
            req = dict(action='folder', mode='remove', key='desk', prior=prior, info=info)
            with self.assertRaises(desk.Denied):
                desk.folder_change(req)
            req['localRecovery'] = True
            raw = {'desk': dict(path=str(path), smb_name='desk', smb_read_only=1, smb_guest_access=0, smb_shared=1, smb_sealed=1)}
            original = desk.run

            def read_only(*args, **kwargs):
                if args[0] == desk.SHARE:
                    return json.dumps({} if admin.called else raw)
                return original(*args, **kwargs)

            with patch.object(desk, 'run', side_effect=read_only):
                with self.assertRaises(desk.Denied):
                    desk.folder_change(dict(req, info=dict(info, inode=info['inode'] + 1)))
                admin.assert_not_called()
                inverse = desk.folder_change(req)['inverse']
            self.assertEqual(admin.call_args.args[0], [desk.SHARE, '-r', 'desk'])
            self.assertTrue(admin.call_args.kwargs['protect'])
            self.assertEqual(document.read_text(), 'keep')
            self.assertEqual(inverse['mode'], 'add')
            self.assertEqual(inverse['path'], str(path))

    def test_smb_address_pause_encryption_and_recovery_preserve_record_and_acl(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, SSH_CONNECTION=''), \
                patch.object(desk, 'managed', return_value={}) as managed:
            path = str(Path(tmp).resolve())
            raw = {'record': dict(path=path, smb_name='이전 주소', smb_read_only='1', smb_guest_access='0',
                                  smb_shared='1', smb_sealed='1')}
            original = desk.run

            def read_only(*args, **kwargs):
                if args[0] == desk.SHARE:
                    return json.dumps(raw)
                return original(*args, **kwargs)

            def approve(cmd, guard, protect):
                self.assertTrue(protect)
                self.assertEqual(cmd[:3], [desk.SHARE, '-e', 'record'])
                flags = dict(zip(cmd[3::2], cmd[4::2]))
                raw['record'].update(smb_name=flags['-S'], smb_shared=flags['-s'][-1], smb_sealed=flags['-E'],
                                     smb_read_only=flags['-R'], smb_guest_access=flags['-g'][-1])

            with patch.object(desk, 'run', side_effect=read_only), patch.object(desk, 'admin', side_effect=approve) as admin:
                prior = desk.shares()['record']
                self.assertFalse(prior['guest'])
                req = dict(action='folder', mode='edit', key='record', prior=prior, info=prior['acl'], name='새 주소',
                           shared=False, sealed=False, readOnly=True, guest=False, localRecovery=True)
                with self.assertRaises(desk.Denied):
                    desk.folder_change(req)
                managed.return_value = {'DisabledPreferencePanes': ['com.apple.Sharing-Settings.extension']}
                with self.assertRaises(desk.Denied):
                    desk.folder_change(dict(req, expand=True))
                managed.return_value = {}
                raw['other'] = dict(raw['record'], path=path + '/other', smb_name='Office')
                with self.assertRaisesRegex(desk.Denied, '이미 공유'):
                    desk.folder_change(dict(req, name='office', expand=True))
                del raw['other']
                admin.assert_not_called()
                inverse = desk.folder_change(dict(req, expand=True))['inverse']
                self.assertEqual(inverse['prior'], dict(prior, name='새 주소', shared=False, sealed=False))
                self.assertIn('이전 주소', desk.recovery_label(dict(inverse=inverse)))
                self.assertIn('암호화 필수', desk.recovery_label(dict(inverse=inverse)))
                desk.folder_change(inverse)
                self.assertEqual(desk.shares()['record'], prior)

    def test_probe_rejects_two_aliases_for_one_account_and_reports_unexpected_access(self):
        folder = dict(path='/sample')
        req = dict(action='probe', key='test', prior=folder, allow='permitted', deny='blocked')
        with patch.object(desk, 'shares', return_value={'test': folder}), \
                patch.object(desk, 'run', side_effect=['501', '501', '501', '502', '0', '0']):
            with self.assertRaises(desk.Denied):
                desk.dispatch(req)
            self.assertIn('기대와 다름', desk.dispatch(req)['message'])

    def test_acl_grant_and_revoke_leave_existing_and_inherited_rights_untouched(self):
        existing = [' 0: group:everyone deny delete', ' 1: user:reader allow list',
                    ' 2: user:reader inherited allow list,search']
        args = ('user', 'reader', 'list,search')
        grant, index = desk.acl_command('grant', *args, existing, '/sample')
        self.assertEqual(grant, ['/bin/chmod', '+a#', '1', 'user:reader allow list,search', '/sample'])
        with self.assertRaises(desk.Denied):
            desk.acl_command('revoke', *args, existing, '/sample')
        changed = [existing[0], ' 1: user:reader allow search,list', ' 2: user:reader allow list',
                   ' 3: user:reader inherited allow list,search']
        revoke, _ = desk.acl_command('revoke', *args, changed, '/sample', index)
        self.assertEqual(revoke, ['/bin/chmod', '-a#', '1', '/sample'])
        with self.assertRaises(desk.Denied):
            desk.acl_command('revoke', *args, changed, '/sample', 3)

    def test_passive_scope_never_touches_shared_paths_or_returns_account_names(self):
        raw = {'private': dict(path='/Volumes/offline', smb_name='private', smb_read_only=1,
                               smb_guest_access=0, smb_shared=1, smb_sealed=1)}
        with patch.object(desk, 'managed', return_value={}), patch.object(desk, 'acl') as inspect, \
                patch.object(desk, 'run', return_value=json.dumps(raw)), \
                patch.object(desk, 'service_members', return_value='GroupMembership: private-user'), \
                patch.object(desk, 'services', return_value={'smb': '서비스 활성'}):
            result = desk.dispatch(dict(action='sharingScope'))
            inspect.assert_not_called()
            self.assertIn('smb-enabled', result['scope'])
            self.assertNotIn('private', str(result))
            self.assertNotIn('/Volumes', str(result))

    def test_registered_service_becoming_enabled_expands_scope(self):
        registered = set(desk.scope({}, {'ssh': '서비스 등록됨'}))
        enabled = set(desk.scope({}, {'ssh': '서비스 활성'}))
        self.assertLess(registered, enabled)

    def test_scope_detects_exposure_without_disclosing_sensitive_values(self):
        share = dict(name='private', path='/srv/test/private', shared=True, sealed=True, guest=False, readOnly=True,
                     acl=dict(mode=0o700, rules=[]))
        before = set(desk.scope({'private': share}, {}))
        for change in [dict(guest=True), dict(readOnly=False), dict(sealed=False), dict(acl=dict(mode=0o755, rules=[])),
                       dict(acl=dict(mode=0o700, rules=['0: user:managed allow read']))]:
            increased = set(desk.scope({'private': dict(share, **change)}, {})) - before
            self.assertTrue(increased)
            self.assertNotIn('private', str(increased))
            self.assertNotIn('managed', str(increased))


class DeviceSafety(unittest.TestCase):
    def test_private_wireless_pairing_uses_stdin_and_rejects_public_or_persistent_ports(self):
        for address in ['8.8.8.8:12345', '127.0.0.1:12345', '192.168.1.2:5555', '10.0.0.2:22', 'host:1234', '10.0.0.1:99999']:
            with self.assertRaises(desk.Denied):
                desk.endpoint(address)
        with patch.object(desk, 'network', return_value='private'), patch.object(desk, 'run', return_value='Successfully paired') as run:
            req = dict(action='pair', address='10.0.0.7:31001', network=True, owner=True, code='987654')
            reply = desk.wireless(req, 'adb')
            self.assertNotIn(req['code'], str(reply))
            self.assertNotIn(req['code'], run.call_args.args)
            self.assertEqual(run.call_args.kwargs['data'], '987654\n')
            with self.assertRaises(desk.Denied):
                desk.wireless(dict(req, action='connect', pairAddress=req['address']), 'adb')

    def test_group_by_approved_identity_not_model_and_invalidate_changed_route(self):
        lines = ['List of devices attached', 'AAA device usb:1 model:Phone transport_id:1',
                 '192.168.1.7:35911 device model:Phone transport_id:2', 'BBB device usb:2 model:Phone transport_id:3',
                 'CCC unauthorized usb:3 model:Phone transport_id:4']

        def listing(*args, **kwargs):
            if args[1] == 'devices':
                return '\n'.join(lines)
            return 'device-one' if args[2] in ('1', '2') else 'device-two'

        with patch.object(desk, 'run', side_effect=listing), patch.object(desk, 'network', return_value='network-one') as network:
            usb, wifi, other, untrusted = desk.android('adb')
            self.assertEqual(usb['device'], wifi['device'])
            self.assertNotEqual(usb['id'], wifi['id'])
            self.assertNotEqual(usb['device'], other['device'])
            req = dict(id=wifi['id'], owner=True, network=True)
            network.return_value = 'network-two'
            for rows, target in [(desk.android('adb'), req), ([wifi, other], dict(req, id=usb['id'])),
                                 ([untrusted], dict(req, id=untrusted['id'])), ([wifi], dict(req, network=False)),
                                 ([wifi, wifi], req), ([wifi], dict(req, owner=False))]:
                with self.assertRaises(desk.Denied):
                    desk.select(rows, target)

    def test_mdns_alias_never_authorizes_input_or_duplicates_confirmed_endpoint(self):
        address = '10.0.0.7:35353'
        rows = ['List of devices attached', 'AAA device model:Phone transport_id:1',
                'adb-AAA._adb-tls-connect._tcp device model:Phone transport_id:2']

        def listing(*args, **kwargs):
            if args[1] == 'devices':
                return '\n'.join(rows)
            if args[1] == 'mdns':
                return 'adb-AAA _adb-tls-connect._tcp. ' + address
            return 'serial'

        with patch.object(desk, 'run', side_effect=listing), patch.object(desk, 'network', return_value='lan'):
            usb, alias = desk.android('adb')
            self.assertEqual(usb['device'], alias['device'])
            with self.assertRaises(desk.Denied):
                desk.select([alias], dict(id=alias['id'], owner=True, network=True))
            rows.append(address + ' device model:Phone transport_id:3')
            usb, direct = desk.android('adb')
            self.assertTrue(direct['ready'])
            self.assertEqual(direct['transport'], '3')
            rows[1] = 'AAA device model:Different transport_id:1'
            with self.assertRaises(desk.Denied):
                desk.select(desk.android('adb'), dict(id=direct['id'], owner=True, network=True))
            rows[1] = 'AAA device model:Phone transport_id:1'
            rows.append('BBB device model:Phone transport_id:4')
            with self.assertRaises(desk.Denied):
                desk.select(desk.android('adb'), dict(id=direct['id'], owner=True, network=True))

    def test_only_selected_offline_transport_can_be_disconnected(self):
        listing = 'List of devices attached\n10.0.0.7:35353 offline transport_id:5'
        with patch.object(desk, 'run', return_value=listing):
            row, = desk.android('adb')
        req = dict(action='disconnect', owner=True, network=True, id=row['id'])
        with patch.object(desk, 'executable', return_value='adb'), patch.object(desk, 'run') as run, \
                patch.object(desk, 'android', side_effect=[[row], [dict(row, id='new')], [row], []]):
            with self.assertRaises(desk.Denied):
                desk.phone_action(dict(req, action='session'))
            with self.assertRaises(desk.Denied):
                desk.phone_action(req)
            run.assert_not_called()
            desk.phone_action(req)
            run.assert_called_once_with('adb', 'disconnect', '10.0.0.7:35353')

    def test_iphone_missing_serial_and_duplicate_usb_are_not_all_one_trusted_phone(self):
        records = [{'USB Product Name': 'iPhone', 'USB Serial Number': x, 'locationID': n}
                   for n, x in enumerate(['', '', '000A1111', '000A1111'])]
        xcode = dict(identifier='000A-1111', interface='usb', available=True,
                     platform='com.apple.platform.iphoneos', modelCode='iPhone12,1')
        with patch.object(desk, 'run', side_effect=[plistlib.dumps(records).decode(), 'xcdevice', json.dumps([xcode])]):
            phones = desk.iphones()
        self.assertEqual(len({row['id'] for row in phones}), 4)
        self.assertEqual(len({row['device'] for row in phones}), 3)
        self.assertFalse(any(row['ready'] for row in phones))

    def test_stop_before_start_and_app_exit_never_launch_or_leave_input_running(self):
        token = 'A' * 36
        row = dict(serial='android-A', title='Phone', transport='7', device='123456abcdef', route='USB')
        with tempfile.TemporaryDirectory() as tmp, patch.object(desk, 'ROOT', Path(tmp)), \
                patch.object(desk, 'executable', return_value='scrcpy'), patch.object(desk, 'check_transport'), \
                patch.object(desk.subprocess, 'Popen') as launch:
            desk.phone_action(dict(action='stop', token=token))
            with self.assertRaises(desk.Denied):
                desk.watch(dict(token=token, appPID=os.getppid()), 'adb', row)
            launch.assert_not_called()
            child = Mock()
            child.poll.return_value = None
            desk.supervise(child, Path(tmp) / 'unused', -1, 'adb', row)
            child.send_signal.assert_called_once_with(signal.SIGINT)
            child.wait.assert_called_once_with(timeout=3)

    def test_live_session_stops_on_detach_device_swap_or_network_change(self):
        device = desk.digest(['android', 'serial'])
        row = dict(id=desk.digest([device, '10.0.0.7:35555', '5', 'lan']), serial='10.0.0.7:35555',
                   transport='5', route='Wi-Fi')
        for state, serial, network in [('offline', '', 'lan'), ('device', 'other', 'lan'), ('device', 'serial', 'guest')]:
            with patch.object(desk, 'run', side_effect=[state, serial]), patch.object(desk, 'network', return_value=network), \
                    self.assertRaises(desk.Denied):
                desk.check_transport('adb', row)

    def test_bridge_pins_transport_and_rejects_drop_install_and_different_serial(self):
        row = dict(serial='android-A', title='Phone', transport='7', device='123456abcdef', route='USB')
        args = desk.session_args({}, 'scrcpy', row)
        self.assertIn('--window-title=MARU · Phone · 123456 · USB', args)
        self.assertIn('--no-control', args)
        self.assertIn('--no-clipboard-autosync', args)
        mouse = desk.session_args(dict(input=True, sync=True), 'scrcpy', row)
        self.assertIn('--keyboard=disabled', mouse)
        self.assertIn('--no-clipboard-autosync', mouse)
        manual = desk.session_args(dict(input=True, clipboard=True), 'scrcpy', row)
        self.assertNotIn('--keyboard=disabled', manual)
        self.assertIn('--no-clipboard-autosync', manual)
        with tempfile.TemporaryDirectory() as tmp:
            bridge = Path(tmp) / 'bridge'
            desk.bridge('/bin/echo', row, bridge)
            self.assertEqual(subprocess.check_output([bridge, '-s', 'android-A', 'get-state'], text=True), '-t 7 get-state\n')
            for args in [['-s', 'android-B', 'shell'], ['-s', 'android-A', 'install', 'file.apk'],
                         ['-s', 'android-A', 'push', 'file', '/sdcard/Download/file'], ['-d', 'shell']]:
                self.assertNotEqual(subprocess.run([bridge] + args).returncode, 0)

    def test_inventory_keeps_wired_phone_when_adb_is_unavailable(self):
        wired = desk.iphone_row('000A1111', 'USB', True, 'iPhone')
        with patch.object(desk, 'iphones', return_value=[wired]), patch.object(desk, 'executable', return_value='adb'), \
                patch.object(desk, 'android', side_effect=desk.Denied('timeout')):
            inventory = desk.mobile()
        self.assertIn('ADB', inventory['warnings'][0])
        self.assertEqual(inventory['rows'][0]['device'], wired['device'])
        self.assertNotIn(wired['serial'], str(inventory))

    def test_iphone_identity_merges_usb_and_wireless_but_not_trust(self):
        usb = desk.iphone_row('000A1111', 'USB', False, 'iPhone')
        wifi = desk.iphone_row('000a-1111', 'Wi-Fi', True, 'iPhone')
        self.assertEqual(usb['device'], wifi['device'])
        with self.assertRaises(desk.Denied):
            desk.select([usb, wifi], dict(owner=True, id=usb['id']))


if __name__ == '__main__':
    unittest.main()
