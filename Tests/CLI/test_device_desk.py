import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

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

    def test_scope_detects_exposure_without_disclosing_sensitive_values(self):
        share = dict(name='private', path='/Users/test/private', shared=True, sealed=True, guest=False, readOnly=True,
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

    def test_live_session_stops_on_detach_device_swap_or_network_change(self):
        device = desk.digest(['android', 'serial'])
        row = dict(id=desk.digest([device, '10.0.0.7:35555', '5', 'lan']), serial='10.0.0.7:35555',
                   transport='5', route='Wi-Fi')
        for state, serial, network in [('offline', '', 'lan'), ('device', 'other', 'lan'), ('device', 'serial', 'guest')]:
            with patch.object(desk, 'run', side_effect=[state, serial]), patch.object(desk, 'network', return_value=network), \
                    self.assertRaises(desk.Denied):
                desk.check_transport('adb', row)

    def test_bridge_pins_transport_and_rejects_drop_install_and_different_serial(self):
        row = dict(serial='android-A', title='Phone', transport='7')
        args = desk.session_args({}, 'scrcpy', row)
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

    def test_iphone_identity_merges_usb_and_wireless_but_not_trust(self):
        usb = desk.iphone_row('000A1111', 'USB', False, 'iPhone')
        wifi = desk.iphone_row('000a-1111', 'Wi-Fi', True, 'iPhone')
        self.assertEqual(usb['device'], wifi['device'])
        with self.assertRaises(desk.Denied):
            desk.select([usb, wifi], dict(owner=True, id=usb['id']))


if __name__ == '__main__':
    unittest.main()
