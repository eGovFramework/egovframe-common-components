from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import node_restore as dr


class NodeRestore(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.source, self.copies, self.targets = (self.base / name for name in ('내보내기', '사본', '격리'))
        for folder in (self.source, self.copies, self.targets):
            folder.mkdir()
        self.state = self.base / 'app' / 'plans'
        self.now = ['boot-a', 1000 * 10**9, 500 * 10**9]
        for change in (patch.object(dr, '_STATE', self.state), patch.object(dr, '_clock', side_effect=lambda: self.now)):
            change.start()
            self.addCleanup(change.stop)
        self.file = self.source / '자료 계약.bin'
        self.file.write_bytes(b'opaque\x00\xffdata')
        self.backup = dict(kind='backup', source=str(self.source), destination=str(self.copies), rehearsal=True)

    def plan(self, request=None):
        return dr.dispatch('dr-plan', request if request is not None else self.backup)

    def apply(self, request, plan=None):
        if plan is None:
            plan = self.plan(request)
        return dr.dispatch('dr-apply', dict(request, token=plan['token'], confirmed=True))

    def restore(self, result):
        return dict(kind='restore', source=result['path'], destination=str(self.targets), rehearsal=True)

    def test_round_trip_is_opaque_private_and_preserves_previous_generations(self):
        self.file.chmod(0o755)
        (self.source / '빈 폴더').mkdir()
        (self.source / '.숨김').write_bytes(b'')
        original = self.source / 'cafe\u0301'
        original.write_bytes(b'no normalization of file contents')
        existing = self.targets / 'existing'
        existing.write_bytes(b'unrelated')
        plan = self.plan()
        self.assertFalse(list(self.copies.iterdir()))
        self.assertNotIn('자료 계약', str(plan))
        self.assertNotIn(str(self.source), str(plan))
        self.assertNotIn(plan['token'], ''.join(p.read_text() for p in self.state.iterdir()))
        saved = self.apply(self.backup, plan)
        root = Path(saved['path'])
        self.assertEqual(plan['backupID'], saved['backupID'])
        raw = (root / 'manifest.json').read_bytes()
        self.assertEqual(hashlib.sha256(raw).hexdigest(), saved['backupID'])
        manifest = json.loads(raw)
        entry = manifest['entries'][self.file.name]
        self.assertEqual(entry['mode'], 0o755)
        self.assertEqual(entry['sha256'], hashlib.sha256(self.file.read_bytes()).hexdigest())
        self.assertTrue(manifest['rehearsal'])
        self.assertIn('café', manifest['entries'])
        self.assertEqual(stat.S_IMODE((root / 'data' / self.file.name).stat().st_mode), 0o600)
        second = self.apply(self.backup)
        self.assertNotEqual(saved['backupID'], second['backupID'])
        self.file.write_bytes(b'new source revision')
        restored = self.apply(self.restore(saved))
        output = Path(restored['path'])
        self.assertEqual(restored['backupID'], saved['backupID'])
        self.assertTrue(restored['verified'] and restored['rehearsal'] and restored['verifiedAt'] > 0)
        self.assertEqual(output.parent, self.targets)
        self.assertEqual((output / self.file.name).read_bytes(), b'opaque\x00\xffdata')
        self.assertEqual(stat.S_IMODE((output / self.file.name).stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o755)
        self.assertEqual((output / original.name).read_bytes(), original.read_bytes())
        self.assertTrue((output / '빈 폴더').is_dir())
        self.assertTrue((output / '.숨김').is_file())
        self.assertEqual(existing.read_bytes(), b'unrelated')
        self.assertNotEqual(self.apply(self.restore(saved))['path'], str(output))
        self.assertEqual((root / 'manifest.json').read_bytes(), raw)

    def test_restore_warns_about_permission_and_execution_loss_before_and_after_approval(self):
        self.source.chmod(0o755)
        self.file.chmod(0o755)
        for name in ('first', 'second', 'third'):
            item = self.source / name
            item.write_bytes(b'data')
            item.chmod(0o644)
        for rehearsal in (True, False):
            with self.subTest(rehearsal=rehearsal), patch.object(dr, '_media', return_value=['a', 'b']):
                saved = self.apply(dict(self.backup, rehearsal=rehearsal))
                request = dict(self.restore(saved), rehearsal=rehearsal)
                plan = self.plan(request)
                self.assertNotIn('verified', plan)
                self.assertIn('예상 권한 차이 5건', plan['message'])
                restored = self.apply(request, plan)
                output = Path(restored['path'])
                self.assertEqual(stat.S_IMODE((output / self.file.name).stat().st_mode), 0o600)
                comparison = dr.dispatch('dr-compare', dict(source=saved['path'], destination=str(output)))
                for result in (restored, comparison):
                    self.assertTrue(result['verified'])
                    self.assertIn('파일 내용·목록 일치', result['message'])
                for result in (plan, restored, comparison):
                    self.assertIn('권한 차이 5건', result['message'])
                    self.assertIn('파일 1개는 실행 권한', result['message'])
                    row = next(row for row in result['rows'] if row['id'] == 'modes')
                    self.assertEqual(row['status'], '5건')
                    self.assertTrue(row['warning'])
                    self.assertIn('직접 실행할 수 없습니다', row['detail'])
                    self.assertNotIn(self.file.name, str(result))
                    self.assertNotIn(str(self.base), result['message'] + str(result['rows']))

    def test_matching_private_modes_do_not_warn_or_hide_content_changes(self):
        self.source.chmod(0o700)
        self.file.chmod(0o600)
        saved = self.apply(self.backup)
        request = self.restore(saved)
        plan = self.plan(request)
        restored = self.apply(request, plan)
        compare = dict(source=saved['path'], destination=restored['path'])
        matching = dr.dispatch('dr-compare', compare)
        self.assertTrue(matching['verified'])
        (Path(restored['path']) / self.file.name).write_bytes(b'changed')
        changed = dr.dispatch('dr-compare', compare)
        self.assertFalse(changed['verified'])
        self.assertIn('내용·종류 변경 1건', changed['message'])
        self.assertNotIn('목록 일치', changed['message'])
        for result in (plan, restored, matching, changed):
            self.assertIn('권한 차이 0건', result['message'])
            self.assertNotIn('실행 권한', result['message'])
            row = next(row for row in result['rows'] if row['id'] == 'modes')
            self.assertFalse(row['warning'])

    def test_compare_counts_content_and_permission_deltas_without_changing_files(self):
        self.source.chmod(0o700)
        other = self.source / 'private-field'
        other.write_bytes(b'preserve')
        self.file.chmod(0o755)
        saved = self.apply(self.backup)
        output = Path(self.apply(self.restore(saved))['path'])
        request = dict(source=saved['path'], destination=str(output))
        result = dr.dispatch('dr-compare', request)
        self.assertTrue(result['verified'])
        self.assertTrue(next(row for row in result['rows'] if row['id'] == 'modes')['warning'])
        (output / self.file.name).write_bytes(b'X' * self.file.stat().st_size)
        (output / other.name).unlink()
        (output / 'extra').mkdir()
        diff = dr.dispatch('dr-compare', request)
        self.assertFalse(diff['verified'])
        self.assertNotIn('private-field', str(diff))
        self.assertNotIn('verifiedAt', diff)
        rows = {row['id']: row['status'] for row in diff['rows']}
        for key in ('changed', 'missing', 'extra', 'modes'):
            self.assertEqual(rows[key], '1건')
        self.assertIn('권한 차이 1건', diff['message'])
        self.assertIn('파일 1개는 실행 권한', diff['message'])
        self.assertFalse((output / other.name).exists())
        self.assertEqual((output / self.file.name).read_bytes(), b'X' * self.file.stat().st_size)
        self.assertEqual((Path(saved['path']) / 'data' / other.name).read_bytes(), b'preserve')

    def test_rejects_tamper_even_between_review_and_use(self):
        for change in ('payload', 'manifest', 'extra', 'mode', 'hardlink', 'symlink', 'renamed'):
            with self.subTest(change=change):
                saved = self.apply(self.backup)
                request = self.restore(saved)
                plan = self.plan(request)
                root = Path(saved['path'])
                file = root / 'data' / self.file.name
                if change == 'payload':
                    file.write_bytes(b'X' * file.stat().st_size)
                elif change == 'manifest':
                    manifest = root / 'manifest.json'
                    manifest.write_bytes(manifest.read_bytes().replace(b'"rehearsal":true', b'"rehearsal":false'))
                elif change == 'extra':
                    (root / '.extra').touch()
                elif change == 'mode':
                    file.chmod(0o644)
                elif change == 'hardlink':
                    os.link(file, self.base / 'alias')
                elif change == 'symlink':
                    file.unlink()
                    file.symlink_to(self.file)
                else:
                    request['source'] = str(root.rename(self.copies / 'other'))
                with self.assertRaises(ValueError):
                    self.apply(request, plan)
                with self.assertRaises(ValueError):
                    self.plan(request)
                with self.assertRaises(ValueError):
                    dr.dispatch('dr-compare', dict(source=request['source'], destination=str(self.source)))
                self.assertFalse(list(self.targets.iterdir()))

    def test_recomputed_manifest_cannot_supply_file_paths(self):
        saved = self.apply(self.backup)
        root = Path(saved['path'])
        manifest = root / 'manifest.json'
        raw = manifest.read_bytes().replace(self.file.name.encode(), b'../outside')
        manifest.write_bytes(raw)
        renamed = root.rename(self.copies / ('maru-backup-' + hashlib.sha256(raw).hexdigest()))
        with self.assertRaises(ValueError):
            self.plan(dict(self.restore(saved), source=str(renamed)))
        self.assertFalse((self.targets / 'outside').exists())

    def test_unsafe_roots_and_overlaps_are_refused(self):
        nested = self.source / 'nested'
        nested.mkdir()
        link = self.base / 'link'
        link.symlink_to(self.source)
        for src, dst in [(self.source, nested), (nested, self.source), (self.source, self.source),
                         (self.source, link), (link / 'nested', self.copies), (self.file, self.copies),
                         (self.source, self.base / 'missing'), (self.source, '/'), ('relative', self.copies),
                         (str(self.source) + '/../' + self.source.name, self.copies),
                         (self.source, self.state.parent), ('/bad\ud800', self.copies)]:
            with self.subTest(source=src, destination=dst), self.assertRaises(ValueError) as error:
                self.plan(dict(self.backup, source=str(src), destination=str(dst)))
            self.assertNotIn(str(self.base), str(error.exception))
        self.assertFalse((self.base / 'missing').exists())

    def test_rejects_link_and_special_file_without_following_or_blocking(self):
        dangerous = self.source / 'unsafe'
        for make in (lambda: dangerous.symlink_to(self.copies), lambda: dangerous.symlink_to(self.file),
                     lambda: os.link(self.file, dangerous), lambda: os.mkfifo(dangerous)):
            make()
            with self.assertRaises(ValueError):
                self.plan()
            dangerous.unlink()
        (self.source / 'a\nb').touch()
        with self.assertRaises(ValueError):
            self.plan()
        self.assertFalse(list(self.copies.iterdir()))

    def test_requires_explicit_confirm_and_binds_selections_and_revisions(self):
        plan = self.plan()
        for value in (1, 'true', False):
            with self.assertRaises(ValueError):
                dr.dispatch('dr-apply', dict(self.backup, token=plan['token'], confirmed=value))
        other = self.base / 'other'
        other.mkdir()
        with self.assertRaises(ValueError):
            self.apply(dict(self.backup, destination=str(other)), plan)
        with self.assertRaises(ValueError):
            self.apply(self.backup, plan)
        plan = self.plan()
        before = self.file.stat()
        self.file.write_bytes(b'X' * before.st_size)
        os.utime(self.file, ns=(before.st_atime_ns, before.st_mtime_ns))
        with self.assertRaises(ValueError):
            self.apply(self.backup, plan)
        plan = self.plan()
        self.copies.rename(self.base / 'former')
        self.copies.mkdir()
        with self.assertRaises(ValueError):
            self.apply(self.backup, plan)
        self.assertFalse(list(self.copies.iterdir()))
        self.assertFalse(list(other.iterdir()))

    def test_time_limit_reboot_clock_change_and_concurrent_replay(self):
        for boot, wall, mono in [('boot-a', 300, 300), ('boot-b', 1, 1), ('boot-a', -1, 1), ('boot-a', 1, 10)]:
            self.now = ['boot-a', 1000 * 10**9, 500 * 10**9]
            plan = self.plan()
            self.now = [boot, (1000 + wall) * 10**9, (500 + mono) * 10**9]
            with self.assertRaises(ValueError):
                self.apply(self.backup, plan)
        plan = self.plan()
        self.now = [self.now[0], self.now[1] + 299 * 10**9, self.now[2] + 299 * 10**9]
        with ThreadPoolExecutor(max_workers=2) as pool:
            attempts = [pool.submit(self.apply, self.backup, plan) for _ in range(2)]
        self.assertEqual(sum(future.exception() is None for future in attempts), 1)
        self.assertEqual(sum(isinstance(future.exception(), ValueError) for future in attempts), 1)
        self.assertEqual(len(list(self.copies.iterdir())), 1)
        with self.assertRaises(ValueError):
            self.apply(self.backup, plan)

    def test_empty_export_quota_and_space_loss_refuse_publication(self):
        with self.assertRaises(ValueError):
            self.plan(dict(self.backup, source=str(self.targets)))
        for name, value in [('_MAX_ENTRIES', 0), ('_MAX_BYTES', 1), ('_MAX_MANIFEST', 10)]:
            with patch.object(dr, name, value), self.assertRaises(ValueError):
                self.plan()
        plan = self.plan()
        full = SimpleNamespace(f_bavail=0, f_frsize=4096, f_files=0)
        with patch.object(dr.os, 'fstatvfs', return_value=full), self.assertRaises(ValueError):
            self.apply(self.backup, plan)
        self.assertFalse(list(self.copies.iterdir()))

    def test_mid_copy_source_mutation_and_corrupt_write_never_publish(self):
        original = dr._copy
        for source_change in (True, False):
            plan = self.plan()
            def intervene(fd, size, output):
                digest = original(fd, size, output)
                if output is not None:
                    if source_change:
                        (self.source / 'late').touch()
                    else:
                        os.write(output, b'corrupt')
                return digest
            with patch.object(dr, '_copy', side_effect=intervene), self.assertRaises(ValueError):
                self.apply(self.backup, plan)
            self.assertFalse(list(self.copies.iterdir()))
            self.assertTrue(self.file.exists())

    def test_unexpected_stage_addition_is_not_published_or_deleted(self):
        original = dr._copy
        def intervene(fd, size, output):
            digest = original(fd, size, output)
            if output is not None:
                stage = next(self.copies.iterdir())
                (stage / 'unrelated').write_bytes(b'preserve')
            return digest
        with patch.object(dr, '_copy', side_effect=intervene), self.assertRaises(ValueError):
            self.apply(self.backup)
        self.assertFalse(list(self.copies.glob('maru-backup-*')))
        self.assertEqual(next(self.copies.glob('.maru-dr-*/unrelated')).read_bytes(), b'preserve')

    def test_atomic_publish_will_not_replace_even_an_empty_late_collision(self):
        publish = dr._publish
        collisions = []
        def collide(parent, stage, final):
            path = self.copies / final
            path.mkdir()
            collisions.append((path, path.stat().st_ino))
            publish(parent, stage, final)
        with patch.object(dr, '_publish', side_effect=collide), self.assertRaises(ValueError):
            self.apply(self.backup)
        path, inode = collisions[0]
        self.assertEqual(list(self.copies.iterdir()), [path])
        self.assertEqual(path.stat().st_ino, inode)
        self.assertFalse(list(path.iterdir()))

    def test_real_work_cannot_consume_rehearsal_or_replaced_volume(self):
        synthetic = self.apply(self.backup)
        with patch.object(dr, '_media', return_value=['a', 'b']):
            with self.assertRaises(ValueError):
                self.plan(dict(self.restore(synthetic), rehearsal=False))
            request = dict(self.backup, rehearsal=False)
            plan = self.plan(request)
        with patch.object(dr, '_media', return_value=['a', 'different']), self.assertRaises(ValueError):
            self.apply(request, plan)
        self.assertEqual(list(self.copies.iterdir()), [Path(synthetic['path'])])
        self.assertFalse(list(self.targets.iterdir()))

    def test_separate_partitions_virtual_disks_and_unverified_encryption_are_not_independent(self):
        source = dict(Volumes=[dict(APFSVolumeUUID='A', DeviceIdentifier='disk3s1')],
                      PhysicalStores=[dict(DeviceIdentifier='disk1s1')])
        volume = dict(APFSVolumeUUID='B', FileVault=True, DeviceIdentifier='disk4s1')
        store = dict(DeviceIdentifier='disk2s1')
        backup = dict(Volumes=[volume], PhysicalStores=[store])
        external = dict(Internal=False, VirtualOrPhysical='Physical')
        permissions = dict(GlobalPermissionsEnabled=True)
        def diskutil(*args):
            if args[0] == 'apfs':
                return dict(Containers=[source, backup])
            if args[-1] in ('disk3s1', 'disk4s1'):
                return permissions
            if args[-1] == 'disk1':
                return dict(Internal=False, VirtualOrPhysical='Physical')
            return external
        with patch.object(dr, 'sys', SimpleNamespace(platform='darwin')), \
                patch.object(dr, '_volume_id', side_effect=lambda fd: fd), patch.object(dr, '_diskutil', side_effect=diskutil):
            identity = dr._media('A', 'B', 'backup', False)
            self.assertNotEqual(identity, dr._media('B', 'A', 'restore', False))
            for item, changes in [(volume, dict(FileVault=False)), (volume, dict(CryptoMigrationOn=True)),
                                  (external, dict(Internal=True)), (external, dict(VirtualOrPhysical='Virtual')),
                                  (permissions, dict(GlobalPermissionsEnabled=False)), (store, dict(DeviceIdentifier='disk1s2'))]:
                with patch.dict(item, changes), self.assertRaises(ValueError):
                    dr._media('A', 'B', 'backup', False)
            with self.assertRaises(ValueError):
                dr._media('A', 'A', 'backup', False)
