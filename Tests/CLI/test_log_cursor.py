import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import operations_feed as feed

CHUNK=feed.LOG_CHUNK


def line(name):
    return json.dumps({'event':name}).encode()+b'\n'


class LogCursorTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.old_root=feed.ROOT
        feed.ROOT=Path(self.tmp.name)/'observations'
        self.addCleanup(setattr,feed,'ROOT',self.old_root)
        self.db=feed.database()
        self.addCleanup(self.db.close)
        self.path=Path(self.tmp.name)/'app.log'
        self.path.write_bytes(b'')

    def register(self):
        feed.register_log(self.db,dict(path=str(self.path),kind='unified',interval=60))
        self.key=self.db.execute('SELECT id FROM logs').fetchone()[0]

    def tick(self):
        for entry in self.db.execute('SELECT * FROM logs').fetchall():
            feed.inspect_log(self.db,entry)
        self.db.commit()

    def row(self):
        return self.db.execute('SELECT pos,received,errors,identity FROM logs').fetchone()

    def test_oversized_record_does_not_block_and_tail_is_not_an_event(self):
        # The tail of the oversized record looks like a valid event; it must be dropped.
        self.path.write_bytes(line('first')+b'A'*(CHUNK+5)+line('fake-tail')+line('after'))
        self.register()
        self.tick()
        pos,received,errors,_=self.row()
        self.assertEqual(received,2)  # first + after, never fake-tail
        self.assertEqual(errors,0)
        self.assertEqual(pos,self.path.stat().st_size)
        self.assertEqual(feed.setting(self.db,'status.'+self.key),'레코드 크기 제한 초과')
        self.assertEqual(feed.logs(self.db)[0]['discarded'],1)

    def test_discard_state_survives_between_runs(self):
        self.path.write_bytes(b'B'*(CHUNK+10))
        self.register()
        self.tick()
        self.assertTrue(feed.log_cursor(self.db,self.key)['discard'])
        with open(self.path,'ab') as f:
            f.write(b'still the same record '+line('fake')+line('real'))
        self.tick()
        pos,received,errors,_=self.row()
        self.assertEqual(received,1)
        self.assertEqual(errors,0)
        self.assertFalse(feed.log_cursor(self.db,self.key)['discard'])
        self.assertEqual(feed.log_cursor(self.db,self.key)['dropped'],1)
        self.tick()
        self.assertEqual(feed.setting(self.db,'status.'+self.key),'수집 중')

    def test_partial_line_waits_for_newline(self):
        self.path.write_bytes(line('one')+b'{"event":"tw')
        self.register()
        self.tick()
        self.assertEqual(self.row()[:3],(len(line('one')),1,0))
        with open(self.path,'ab') as f:
            f.write(b'o"}\n')
        self.tick()
        self.assertEqual(self.row()[1:3],(2,0))

    def test_copytruncate_then_growth_beyond_old_size_is_detected(self):
        old=line('a')+line('b')
        self.path.write_bytes(old)
        self.register()
        self.tick()
        inode=os.stat(self.path).st_ino
        with open(self.path,'r+b') as f:  # same inode, truncated then regrown larger
            f.truncate(0)
            f.write(line('x')+line('y')+line('z')+line('w')+line('v'))
        self.assertEqual(os.stat(self.path).st_ino,inode)
        self.assertGreater(self.path.stat().st_size,len(old))
        self.tick()
        pos,received,errors,_=self.row()
        self.assertEqual(received,2+5)
        self.assertEqual(pos,self.path.stat().st_size)
        self.assertIsNotNone(self.db.execute("SELECT 1 FROM events WHERE id=?",('rotation.'+self.key,)).fetchone())

    def test_plain_append_is_not_treated_as_rotation(self):
        self.path.write_bytes(line('a'))
        self.register()
        self.tick()
        with open(self.path,'ab') as f:
            f.write(line('b'))
        self.tick()
        self.assertEqual(self.row()[1],2)
        self.assertIsNone(self.db.execute("SELECT 1 FROM events WHERE id=?",('rotation.'+self.key,)).fetchone())

    def test_no_raw_content_is_stored_in_cursor(self):
        secret=b'{"event":"password=hunter2-secret"}\n'
        self.path.write_bytes(secret)
        self.register()
        self.tick()
        stored=''.join(v for k,v in self.db.execute('SELECT key,value FROM settings WHERE key LIKE ?',('cursor.%',)))
        self.assertNotIn('hunter2',stored)

    def test_replaced_file_keeps_cursor_and_requires_reregistration(self):
        self.path.write_bytes(line('a'))
        self.register()
        self.tick()
        before=self.row()
        replacement=Path(self.tmp.name)/'new.log'
        replacement.write_bytes(line('n')*3)
        os.replace(replacement,self.path)
        self.tick()
        self.assertEqual(self.row(),before)
        self.assertEqual(feed.setting(self.db,'status.'+self.key),'파일 교체 · 재등록 필요')

    def test_backlog_is_bounded_per_run_and_reported_separately(self):
        count=(CHUNK*5)//len(line('r'*40))+10
        self.path.write_bytes(line('r'*40)*count)
        self.register()
        self.tick()
        row=feed.logs(self.db)[0]
        self.assertLess(row['cursor'],self.path.stat().st_size)
        self.assertEqual(row['cursor']+row['backlog'],self.path.stat().st_size)
        self.assertIn('적체',row['detail'])
        self.assertIn('수집기 확인',row['detail'])
        self.tick()
        self.assertEqual(feed.logs(self.db)[0]['backlog'],0)

    def failing_pread(self,fail_at):
        real=os.pread
        calls=[0]
        def fake(*args):
            calls[0]+=1
            if calls[0]==fail_at:
                raise OSError(5,'입출력 오류')
            return real(*args)
        return mock.patch.object(feed.os,'pread',fake)

    def cursor_raw(self):
        return feed.setting(self.db,'cursor.'+self.key)

    def test_unchanged_log_is_not_recollected_and_append_counts_once(self):
        body=line('x'*80)*3  # cursor well past the 64 byte fingerprint window
        self.path.write_bytes(body)
        self.register()
        for _ in range(3):
            self.tick()
        self.assertEqual(self.row()[:3],(len(body),3,0))
        with open(self.path,'ab') as f:
            f.write(line('y'*80))
        self.tick()
        self.tick()
        self.assertEqual(self.row()[:3],(len(body)+len(line('y'*80)),4,0))
        self.assertIsNone(self.db.execute("SELECT 1 FROM events WHERE id=?",('rotation.'+self.key,)).fetchone())

    def test_read_error_keeps_cursor_counters_and_events_consistent(self):
        record=line('r'*100)
        self.path.write_bytes(line('audit disabled')+record*((CHUNK*2)//len(record)))
        self.register()
        before=self.row()
        raw=self.cursor_raw()
        with self.failing_pread(2):
            self.tick()
        self.assertEqual(self.row(),before)
        self.assertEqual(self.cursor_raw(),raw)
        self.assertEqual(feed.setting(self.db,'status.'+self.key),'접근 제한·연결 끊김')
        self.assertIsNone(self.db.execute("SELECT 1 FROM events WHERE id=?",('audit.'+self.key,)).fetchone())
        while feed.logs(self.db)[0]['backlog'] or self.row()[0]==0:
            self.tick()
        self.assertEqual(self.row()[1:3],(1+(CHUNK*2)//len(record),0))
        self.assertEqual(self.db.execute("SELECT total FROM events WHERE id=?",('audit.'+self.key,)).fetchone()[0],1)

    def test_read_error_during_discard_does_not_desynchronize_state(self):
        self.path.write_bytes(b'B'*(CHUNK+10))
        self.register()
        self.tick()
        before=self.row()
        raw=self.cursor_raw()
        with open(self.path,'ab') as f:
            f.write(b'rest '+line('fake-tail')+line('real'))
        with self.failing_pread(3):  # 1: fingerprint, 2: discard remainder, 3: following chunk
            self.tick()
        self.assertEqual(self.row(),before)
        self.assertEqual(self.cursor_raw(),raw)
        self.assertTrue(feed.log_cursor(self.db,self.key)['discard'])
        self.tick()
        self.assertEqual(self.row()[1:3],(1,0))  # only 'real'; the tail of the dropped record stays dropped
        self.assertFalse(feed.log_cursor(self.db,self.key)['discard'])

    def test_deeply_nested_record_is_one_error_and_does_not_block_logs(self):
        deep=Path(self.tmp.name)/'deep.log'
        deep.write_bytes(line('before')+b'['*200000+b'\n'+line('after'))
        other=Path(self.tmp.name)/'other.log'
        other.write_bytes(line('other'))
        feed.register_log(self.db,dict(path=str(deep),kind='unified',interval=60))
        feed.register_log(self.db,dict(path=str(other),kind='unified',interval=60))
        self.tick()
        rows={Path(p).name:(pos,rec,err) for p,pos,rec,err in
              self.db.execute('SELECT path,pos,received,errors FROM logs')}
        self.assertEqual(rows['deep.log'],(deep.stat().st_size,2,1))
        self.assertEqual(rows['other.log'],(other.stat().st_size,1,0))
        self.tick()
        self.assertEqual(self.db.execute("SELECT received,errors FROM logs WHERE path LIKE '%deep.log'").fetchone(),(2,1))

    def test_records_cut_by_chunk_boundary_are_neither_lost_nor_duplicated(self):
        record=line('c'*37)
        self.assertNotEqual(CHUNK%len(record),0)
        count=(CHUNK*5)//len(record)+3
        self.path.write_bytes(record*count)
        self.register()
        for _ in range(4):
            self.tick()
        self.assertEqual(self.row()[:3],(len(record)*count,count,0))
        self.assertEqual(feed.logs(self.db)[0]['discarded'],0)

    def test_remove_clears_cursor_state(self):
        self.path.write_bytes(line('a'))
        self.register()
        self.tick()
        feed.dispatch(self.db,'remove',dict(id=self.key))
        left=self.db.execute("SELECT key FROM settings WHERE key LIKE '%.'||?",(self.key,)).fetchall()
        self.assertEqual(left,[])
        self.assertEqual(self.db.execute('SELECT count(*) FROM logs').fetchone()[0],0)


if __name__=='__main__':
    unittest.main()
