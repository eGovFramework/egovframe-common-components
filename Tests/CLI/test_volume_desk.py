import importlib.util
from pathlib import Path
import tempfile
import time
import unittest


spec = importlib.util.spec_from_file_location('volume_desk', Path(__file__).resolve().parents[2]/'Sources/CLI/volume_desk.py')
desk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desk)


class VolumeDeskTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        previous = desk.ROOT
        self.addCleanup(setattr, desk, 'ROOT', previous)
        desk.ROOT = self.base/'state'
        import operations_feed
        self.addCleanup(setattr, operations_feed, 'ROOT', operations_feed.ROOT)
        operations_feed.ROOT = self.base/'events'
        self.db = desk.db_open()
        self.addCleanup(self.db.close)
        self.source = self.base/'src'
        self.target = self.base/'dst'
        for folder in (self.source,self.target):
            folder.mkdir()
            desk.dispatch(self.db,'register',dict(kind='local',name='동일 이름',path=str(folder)))
        self.a, self.b = reversed(desk.rows(self.db,'volume'))
        self.options = dict(source=self.a['id'],target=self.b['id'],action='copy')
        self.input = self.source/'자료.txt'
        self.input.write_bytes(b'first version')
        self.output = self.target/self.input.name

    def plan(self, **extra):
        options = dict(self.options,**extra)
        result = desk.dispatch(self.db,'preview',options)
        return dict(options,approved=True,token=result['token'])

    def allow(self):
        desk.dispatch(self.db,'write',dict(id=self.b['id'],allow=True))

    def test_approval_bound_to_source_and_destination(self):
        with self.assertRaises(ValueError):
            self.plan()
        self.allow()
        request = self.plan()
        with self.assertRaises(ValueError):
            desk.dispatch(self.db,'approve',dict(request,approved=False))
        self.input.write_bytes(b'another value')
        desk.dispatch(self.db,'approve',request)
        self.assertFalse(self.output.exists())
        self.assertEqual('일시 중지',desk.rows(self.db,'job')[0]['state'])
        request = self.plan()
        self.output.write_bytes(b'newer local edit')
        desk.dispatch(self.db,'approve',request)
        self.assertEqual(b'newer local edit',self.output.read_bytes())
        with self.assertRaises(ValueError):
            desk.dispatch(self.db,'approve',self.plan())
        desk.dispatch(self.db,'approve',self.plan(suffix='보관'))
        self.assertEqual(b'newer local edit',self.output.read_bytes())
        self.assertEqual(b'another value',(self.target/'자료-보관.txt').read_bytes())
        desk.dispatch(self.db,'approve',self.plan(overwrite=True))
        self.assertEqual(self.input.read_bytes(),self.output.read_bytes())
        self.assertEqual([b'newer local edit'],[p.read_bytes() for p in self.target.glob('*.maru-*')])

    def test_replaced_empty_root_and_revoked_vault(self):
        self.allow()
        desk.dispatch(self.db,'approve',self.plan(purpose='vault'))
        desk.assert_available(self.output,self.db)
        self.source.rename(self.base/'old')
        self.source.mkdir()
        with self.assertRaises(ValueError):
            desk.assert_available(self.output,self.db)
        self.source.rmdir()
        (self.base/'old').rename(self.source)
        self.output.write_bytes(b'tampered')
        with self.assertRaises(ValueError):
            desk.assert_available(self.output,self.db)
        self.output.write_bytes(self.input.read_bytes())
        desk.dispatch(self.db,'revoke',dict(id=self.a['id']))
        with self.assertRaises(ValueError):
            desk.assert_available(self.output,self.db)

    def test_no_link_escape_or_case_collision(self):
        self.allow()
        link = self.target/'escape'
        link.symlink_to(self.base)
        with self.assertRaises(ValueError):
            self.plan()
        link.unlink()
        (self.source/'File').write_bytes(b'a')
        (self.target/'file').write_bytes(b'b')
        with self.assertRaises(ValueError):
            self.plan()

    def test_queue_rechecks_write_and_deduplicates_schedules(self):
        self.allow()
        due = int(time.time())+600
        desk.dispatch(self.db,'approve',dict(self.plan(),sprint='run',due=due))
        with self.assertRaises(ValueError):
            desk.dispatch(self.db,'approve',dict(self.plan(),sprint='run',due=due))
        job = desk.rows(self.db,'job')[0]
        desk.dispatch(self.db,'cancel',dict(id=job['id']))
        desk.dispatch(self.db,'approve',dict(self.plan(),queued=True))
        desk.dispatch(self.db,'write',dict(id=self.b['id'],allow=False))
        desk.tick(self.db)
        self.assertFalse(self.output.exists())
        self.assertEqual('일시 중지',desk.rows(self.db,'job')[0]['state'])

    def test_cancelled_sprint_block_cannot_dispatch_approved_copy(self):
        self.allow()
        due=int(time.time())+600
        desk.dispatch(self.db,'approve',dict(self.plan(),sprint='block_abc',due=due))
        from unittest.mock import patch
        with patch.object(desk.time,'time',return_value=due+1):
            desk.dispatch(self.db,'tick',dict(blocks={}))
        self.assertEqual('일시 중지',desk.rows(self.db,'job')[0]['state'])
        self.assertFalse(self.output.exists())

    def test_restic_nanos_and_timezone_offsets(self):
        self.assertAlmostEqual(desk.restic_time('1970-01-01T09:00:01.123456789+09:00'),1.123456)
        self.assertAlmostEqual(desk.restic_time('1970-01-01T00:00:01.2Z'),1.2)

    def test_original_restore_rechecks_verified_tree_and_keeps_current_edit(self):
        self.allow()
        folder = self.source/'restored'
        folder.mkdir()
        verified = folder/'chapter.txt'
        verified.write_bytes(b'verified version')
        current = self.target/'chapter.txt'
        current.write_bytes(b'newer work')
        identity = desk.local_identity(folder,'local')[0]
        revision = desk.digest(list(desk.inventory(dict(self.a,path=str(folder)))))
        desk.save(self.db,'restored',self.a['id'],dict(path=str(folder),identity=identity,
                  original=str(self.target),revision=revision))
        with self.assertRaises(ValueError):
            desk.dispatch(self.db,'approve',self.plan(action='apply'))
        request = self.plan(action='apply',overwrite=True)
        desk.dispatch(self.db,'approve',request)
        self.assertEqual(b'verified version',current.read_bytes())
        self.assertEqual([b'newer work'],[p.read_bytes() for p in self.target.glob('*.maru-*')])
        self.assertFalse(self.output.exists())
        verified.write_bytes(b'corrupted after restore')
        with self.assertRaises(ValueError):
            self.plan(action='apply',overwrite=True)

    def test_local_rsync_and_scp_roundtrip(self):
        self.allow()
        for action in ('rsync','scp'):
            with self.subTest(action=action):
                desk.dispatch(self.db,'approve',self.plan(action=action))
                self.assertEqual('완료',desk.rows(self.db,'job')[0]['state'])
                self.assertEqual(self.input.read_bytes(),self.output.read_bytes())
                self.output.unlink()


if __name__ == '__main__':
    unittest.main()
