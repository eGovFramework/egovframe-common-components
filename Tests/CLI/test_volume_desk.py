import importlib.util
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch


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

    def test_second_vault_copy_cannot_bypass_original_revocation(self):
        self.allow()
        desk.dispatch(self.db,'approve',self.plan(purpose='vault'))
        cache = self.base/'cache'
        cache.mkdir()
        desk.dispatch(self.db,'register',dict(kind='local',name='두 번째 사본',path=str(cache)))
        third = desk.rows(self.db,'volume')[0]
        desk.dispatch(self.db,'write',dict(id=third['id'],allow=True))
        onward = dict(source=self.b['id'],target=third['id'],purpose='vault')
        desk.dispatch(self.db,'approve',self.plan(**onward))
        desk.assert_available(cache/self.input.name,self.db)
        desk.dispatch(self.db,'revoke',dict(id=self.a['id']))
        with self.assertRaises(ValueError):
            desk.assert_available(cache/self.input.name,self.db)
        with self.assertRaises(ValueError):
            self.plan(**onward)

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
        with patch.object(desk.time,'time',return_value=due+1):
            desk.dispatch(self.db,'tick',dict(blocks={}))
        self.assertEqual('일시 중지',desk.rows(self.db,'job')[0]['state'])
        self.assertFalse(self.output.exists())

    def test_browse_single_file_treats_glob_characters_literally(self):
        self.allow()
        chosen = self.source/'원본[12].txt'
        chosen.write_bytes(b'selected')
        other = self.source/'원본1.txt'
        other.write_bytes(b'unselected')
        names = desk.dispatch(self.db,'browse',dict(id=self.a['id']))['changes']
        self.assertIn(chosen.name,names)
        with self.assertRaises(ValueError):
            self.plan(item=chosen.name,include='*.txt')
        desk.dispatch(self.db,'approve',self.plan(item=chosen.name))
        self.assertEqual([p.name for p in self.target.iterdir()],[chosen.name])
        self.assertEqual((self.target/chosen.name).read_bytes(),b'selected')

    def test_pause_and_review_preserve_completed_files_and_require_fresh_approval(self):
        self.allow()
        first = self.source/'a.txt'
        first.write_bytes(b'completed')
        self.output.write_bytes(b'new local edit')
        request = self.plan(include='*.txt',suffix='다른본')
        stage_file = desk.stage_file

        def pause_second(src, entry, stage, plan, progress):
            stage_file(src,entry,stage,plan,progress)
            if entry['name']==self.input.name:
                running = desk.rows(self.db,'job')[0]
                desk.dispatch(self.db,'pause',dict(id=running['id']))

        with patch.object(desk,'stage_file',pause_second):
            desk.dispatch(self.db,'approve',request)
        paused = desk.rows(self.db,'job')[0]
        self.assertEqual('일시 중지',paused['state'])
        self.assertEqual((self.target/'a.txt').read_bytes(),b'completed')
        self.assertEqual(self.output.read_bytes(),b'new local edit')
        extra = self.target/'자료-다른본.txt'
        self.assertFalse(extra.exists())
        self.assertIsNone(desk.fetch(self.db,'approval',paused['id']))
        retry = desk.dispatch(self.db,'retry',dict(id=paused['id']))['form']
        self.assertFalse(retry['approved'])
        self.assertEqual(retry['include'],'*.txt')
        with self.assertRaises(ValueError):
            desk.dispatch(self.db,'approve',request)
        self.input.write_bytes(b'changed before reapproval')
        review = desk.dispatch(self.db,'preview',retry)
        self.assertEqual(review['size'],self.input.stat().st_size)
        desk.dispatch(self.db,'approve',dict(retry,token=review['token'],approved=True))
        self.assertEqual(extra.read_bytes(),self.input.read_bytes())
        self.assertEqual(self.output.read_bytes(),b'new local edit')
        self.assertEqual(desk.dispatch(self.db,'preview',retry)['size'],0)

    def test_recover_interrupted_job_does_not_replay_overwrite_or_schedule(self):
        self.allow()
        self.output.write_bytes(b'local')
        request = dict(self.plan(overwrite=True),queued=True)
        desk.dispatch(self.db,'approve',request)
        job = desk.rows(self.db,'job')[0]
        desk.save(self.db,'job',job['id'],dict(job,state='진행'))
        desk.tick(self.db)
        retry = desk.dispatch(self.db,'retry',dict(id=job['id']))['form']
        self.assertFalse(retry['overwrite'] or retry['queued'] or retry['due'])
        self.assertTrue(desk.dispatch(self.db,'preview',retry)['blocked'])
        self.assertEqual(self.output.read_bytes(),b'local')

    def test_share_requires_current_verified_full_restore(self):
        desk.dispatch(self.db,'write',dict(id=self.a['id'],allow=True))
        checkpoint = dict(id='a'*64,repo=self.b['id'],revision=desk.digest(list(desk.inventory(self.a))))
        desk.save(self.db,'checkpoint',self.a['id'],checkpoint)
        with self.assertRaisesRegex(ValueError,'전체 복원'):
            self.plan(action='share',target='',recovery=checkpoint['id'],propagate=True)
        self.input.write_bytes(b'later')
        with self.assertRaisesRegex(ValueError,'현재 판본'):
            self.plan(action='share',target='',recovery=checkpoint['id'],propagate=True)

    def test_syncthing_conflicts_require_paused_approved_pair_and_preserve_both(self):
        volume = dict(self.a,writable=True,share='sample',device='peer',owner='local',direction='sendreceive')
        desk.save(self.db,'volume',volume['id'],volume)
        conflict = self.source/'자료.sync-conflict-20260101-111111-ABCDEFG.txt'
        conflict.write_bytes(b'remote')
        folder = dict(id='sample',path=str(self.source),type='sendreceive',paused=False,
                      maxConflicts=-1,versioning=dict(type='staggered'),devices=[dict(deviceID='peer')])
        def endpoint(path,body=None,method=None):
            if path=='system/status':
                return dict(myID='local')
            self.assertEqual(path,'config/folders/sample')
            if method=='PATCH':
                folder.update(body)
            return folder

        options = dict(action='resolve',target='',item=conflict.name)
        with patch.object(desk,'syncthing',endpoint):
            self.assertEqual([conflict.name],desk.dispatch(self.db,'conflicts',dict(id=self.a['id']))['changes'])
            with self.assertRaisesRegex(ValueError,'일시 중지'):
                self.plan(**options)
            desk.dispatch(self.db,'pause-sync',dict(id=self.a['id']))
            with self.assertRaises(ValueError):
                desk.dispatch(self.db,'approve',self.plan(**options))
            request = self.plan(**options,overwrite=True)
            folder['devices'].append(dict(deviceID='unapproved'))
            desk.dispatch(self.db,'approve',request)
            self.assertEqual(self.input.read_bytes(),b'first version')
            folder['devices'].pop()
            desk.dispatch(self.db,'approve',self.plan(**options,suffix='보존'))
            self.assertEqual((self.source/'자료-보존.txt').read_bytes(),b'remote')
            desk.dispatch(self.db,'approve',self.plan(**options,overwrite=True))
            self.assertEqual(self.input.read_bytes(),b'remote')
            self.assertEqual(conflict.read_bytes(),b'remote')
            self.assertEqual([f.read_bytes() for f in self.source.glob('*.maru-*')],[b'first version'])
            self.assertTrue(folder['paused'])

    def test_share_monitor_reports_masked_transitions_only(self):
        volume = dict(self.a,writable=True,share='sample',device='peer',direction='receiveonly')
        desk.save(self.db,'volume',volume['id'],volume)
        (self.source/'private.sync-conflict-20260101-111111-ABCDEFG.txt').write_bytes(b'remote')
        observation = dict(message='재연결 대기',paused=False,online=False,sequence=4)
        with patch.object(desk,'sync_observation',return_value=observation.copy()):
            desk.tick(self.db)
            desk.tick(self.db)
        import operations_feed
        with operations_feed.database() as db:
            events = db.execute('SELECT title,total FROM events').fetchall()
        self.assertEqual(len(events),2)
        self.assertTrue(all('private' not in title and 'peer' not in title and count==1 for title,count in events))
        self.assertTrue(any('충돌' in title for title,_ in events))
        self.assertTrue(any('연결 해제' in title for title,_ in events))

    def test_restic_file_selection_and_offset_ordering(self):
        newer,older = 'a'*64,'b'*64
        root = str(self.source)
        snaps = [dict(paths=[root],time='2026-01-01T09:00:00+09:00',id=older),
                 dict(paths=[root],time='2026-01-01T01:00:00Z',id=newer)]
        listing = [dict(message_type='node',path=root,type='dir'),
                   dict(message_type='node',path=str(self.input),type='file',size=13,mode=0o600,mtime=snaps[0]['time']),
                   dict(struct_type='node',path=root+'/old.txt',type='file',size=1,mode=0o640,mtime=snaps[0]['time'])]
        def restic(repo,action,*args):
            return json.dumps(snaps) if action=='snapshots' else '\n'.join(map(json.dumps,listing))

        with patch.object(desk,'restic',restic):
            self.assertEqual(desk.snapshots(self.b)[0]['id'],newer)
            self.assertEqual(desk.dispatch(self.db,'files',dict(id=self.b['id'],snapshot=newer))['changes'],
                             [self.input.name,'old.txt'])
            review = desk.snapshot_tree(self.b,newer,self.input.name)[1]
            self.assertEqual([(n['name'],n['size']) for n in review],[(self.input.name,13)])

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
