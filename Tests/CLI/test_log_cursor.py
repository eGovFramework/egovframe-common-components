import hashlib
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

    def test_escaped_audit_signal_is_decoded_without_retaining_log_text(self):
        self.path.write_bytes(line('감사 중단 private-value'))
        request=dict(path=str(self.path),kind='audit',interval=60)
        result=feed.dispatch(self.db,'register',request)
        key=result['assets'][0]['id']
        self.assertEqual([(r['id'],r['warning']) for r in result['rows']],[('audit.'+key,True)])
        self.assertEqual(self.row()[1:3],(1,0))
        self.assertNotIn('private-value',''.join(self.db.iterdump()))
        nested=json.dumps({'eventID':1,'details':[{'message':'감사 중단'}]}).encode()
        self.assertEqual(feed.scan_log('unified',nested),(1,0,True))

    def test_invalid_utf8_is_one_format_error_not_a_signal(self):
        for kind,record in [('audit',b'{"event":"audit stopped\xff"}'),
                            ('unified',b'{"eventMessage":"\xffadministrator added"}'),
                            ('syslog',b'<12>audit stopped\xff'),('activity',b'CPU \xff')]:
            with self.subTest(kind=kind):
                self.assertEqual(feed.scan_log(kind,record),(0,1,False))
        self.path.write_bytes(b'{"event":"\xff"}\n'+line('valid'))
        self.register()
        self.tick()
        self.assertEqual(self.row()[:3],(self.path.stat().st_size,1,1))
        self.assertEqual(feed.logs(self.db)[0]['status'],'형식 오류')

    def test_format_fault_stays_urgent_until_a_complete_valid_record(self):
        self.path.write_bytes(b'bad json\n')
        request=dict(path=str(self.path),kind='audit',interval=60)
        with mock.patch.object(feed.time,'time',return_value=1000) as clock:
            result=feed.dispatch(self.db,'register',request)
            key=result['assets'][0]['id']
            self.assertEqual(result['assets'][0]['status'],'형식 오류')
            delivery=feed.dispatch(self.db,'tick',dict(background=True,routes=['local']))
            self.assertEqual([(r['title'],r['warning'],r['count']) for r in delivery['deliveries']['local']],
                             [('로그 수집 · 형식 오류',True,1)])
            clock.return_value=1200  # An idle interval is not evidence of recovery.
            for data in (b'',b' \n',line('ok').rstrip(b'\n')):
                with self.path.open('ab') as out:
                    out.write(data)
                result=feed.dispatch(self.db,'tick',{})
                self.assertEqual(result['assets'][0]['status'],'형식 오류')
                self.assertEqual(self.row()[1:3],(0,1))
                self.assertEqual([(r['warning'],r['count']) for r in result['rows']],[(True,1)])
                report=feed.dispatch(self.db,'incident-report',{})
                self.assertIn('collector.'+key,[c['id'] for c in report['causes']])
            with self.path.open('ab') as out:
                out.write(b'\n')
            for _ in range(2):
                result=feed.dispatch(self.db,'tick',{})
                self.assertEqual(result['assets'][0]['status'],'수집 중')
                self.assertEqual(self.row()[1:3],(1,1))
                self.assertEqual([(r['title'],r['warning'],r['count']) for r in result['rows']],
                                 [('로그 수집 재개',False,2)])
            report=feed.dispatch(self.db,'incident-report',{})
            self.assertNotIn('collector.'+key,[c['id'] for c in report['causes']])

    def test_format_fault_survives_temporary_access_loss_after_previous_success(self):
        self.path.write_bytes(line('first')+b'bad json\n')
        self.register()
        self.tick()
        with self.failing_pread(1):
            self.tick()
        self.assertEqual(feed.logs(self.db)[0]['status'],'접근 제한·연결 끊김')
        self.tick()
        self.assertEqual(feed.logs(self.db)[0]['status'],'형식 오류')
        self.assertEqual(self.row()[1:3],(1,1))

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

    def test_copytruncate_with_identical_cursor_tail_collects_alert_and_append_once(self):
        beats=b'{"event":"heartbeat"}\n'*3
        old=b'{"event":"agent started"}\n'+beats
        new=b'{"event":"audit stopped"}\n'+beats+b'{"event":"ok"}\n'
        self.path.write_bytes(old)
        request=dict(path=str(self.path),kind='audit',interval=60)
        key=feed.dispatch(self.db,'register',request)['assets'][0]['id']
        self.assertEqual(self.row()[:3],(92,4,0))
        self.path.write_bytes(new)
        for _ in range(2):
            result=feed.dispatch(self.db,'tick',{})
            self.assertEqual(self.row()[:3],(107,9,0))
            self.assertEqual({r['id']:(r['warning'],r['count']) for r in result['rows']},
                             {'audit.'+key:(True,1),'rotation.'+key:(False,1)})

    def test_tail_only_cursor_upgrades_without_replay_then_detects_middle_rewrite(self):
        padding=line('heartbeat')*50
        old=padding+line('agent started')+padding
        self.path.write_bytes(old)
        self.register()
        self.tick()
        legacy=hashlib.sha256(self.key.encode()+b'\0'+old[-64:]).hexdigest()
        feed.put(self.db,'cursor.'+self.key,json.dumps(dict(fp=legacy)))
        with self.path.open('ab') as out:
            out.write(line('ok'))
        self.tick()
        self.assertEqual(self.row()[1:3],(102,0))
        self.assertEqual(feed.events(self.db),[])
        self.path.write_bytes(padding+line('audit stopped')+padding+line('ok'))
        self.tick()
        self.assertEqual(self.row()[1:3],(204,0))
        self.assertIn('audit.'+self.key,[r['id'] for r in feed.events(self.db)])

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

    def test_fifo_replacement_isolated_from_other_collectors(self):
        self.path.write_bytes(line('first'))
        self.register()
        self.tick()
        before=self.row()
        cursor=self.cursor_raw()
        other=self.path.with_name('other.log')
        other.write_bytes(line('audit stopped'))
        feed.register_log(self.db,dict(path=str(other),kind='audit',interval=60))
        self.path.rename(self.path.with_suffix('.old'))
        os.mkfifo(self.path)
        for _ in range(2):
            result=feed.dispatch(self.db,'tick',dict(background=True))
            by_id={item['id']:item for item in result['assets']}
            self.assertEqual(by_id[self.key]['status'],'파일 교체 · 재등록 필요')
            self.assertEqual(self.db.execute('SELECT pos,received,errors,identity FROM logs WHERE id=?',
                                             (self.key,)).fetchone(),before)
            self.assertEqual(self.cursor_raw(),cursor)
            second,=[row for key,row in by_id.items() if key!=self.key]
            self.assertEqual((second['status'],second['cursor']),('수집 중',other.stat().st_size))
            self.assertEqual({r['id']:r['count'] for r in result['rows']},
                             {'rotation.'+self.key:1,'audit.'+second['id']:1})

    def test_same_file_changes_format_and_interval_without_replaying_records(self):
        first=line('audit disabled')
        self.path.write_bytes(first)
        request=dict(path=str(self.path),kind='audit',interval=60)
        with mock.patch.object(feed.time,'time',return_value=1000) as clock:
            old=feed.dispatch(self.db,'register',request)['assets'][0]
            clock.return_value=1201
            result=feed.dispatch(self.db,'register',dict(request,kind='syslog',interval=300))
            item=result['assets'][0]
            self.assertEqual((item['id'],item['title'],item['status']),
                             (old['id'],'syslog · app.log','수집 중'))
            self.assertIn('예상 주기 300초',item['detail'])
            self.assertEqual(self.row()[:3],(len(first),1,0))
            with self.path.open('ab') as out:
                out.write(b'<12>next record\n')
            result=feed.dispatch(self.db,'tick',dict(background=True))
            self.assertEqual(self.row()[:3],(self.path.stat().st_size,2,0))
            self.assertEqual([(r['id'],r['count']) for r in result['rows']],[('audit.'+old['id'],1)])

    def test_explicit_reregistration_only_resets_a_replaced_source(self):
        request=dict(path=str(self.path),kind='audit',interval=60)
        self.path.write_bytes(line('before')+b'bad json\n'+b'X'*(CHUNK+5))
        first=feed.dispatch(self.db,'register',request)['assets'][0]
        self.assertEqual(first['discarded'],1)
        before=self.row()
        self.path.rename(self.path.with_suffix('.old'))
        data=line('audit stopped')+line('new')
        self.path.write_bytes(data)
        for _ in range(2):
            waiting=feed.dispatch(self.db,'tick',{})
            self.assertEqual(waiting['assets'][0]['status'],'파일 교체 · 재등록 필요')
            self.assertEqual(self.row(),before)
            self.assertEqual([(r['id'],r['count']) for r in waiting['rows'] if r['id'].startswith('rotation.')],
                             [('rotation.'+first['id'],1)])
            self.assertFalse(any(r['id'].startswith('audit.') for r in waiting['rows']))
        for action in ('register','register','tick'):
            result=feed.dispatch(self.db,action,request)
            self.assertEqual([(r['id'],r['status'],r['discarded'],r['backlog']) for r in result['assets']],
                             [(first['id'],'수집 중',0,0)])
            self.assertEqual(self.row()[:3],(len(data),2,0))
            self.assertNotEqual(self.row()[3],before[3])
            self.assertEqual([(r['id'],r['count']) for r in result['rows'] if r['id'].startswith('audit.')],
                             [('audit.'+first['id'],1)])
        with self.path.open('ab') as out:
            out.write(line('next'))
        feed.dispatch(self.db,'register',request)
        self.assertEqual(self.row()[1:3],(3,0))

    def test_direct_reregistration_rejects_link_and_accepts_new_regular_file(self):
        request=dict(path=str(self.path),kind='audit',interval=60)
        self.path.write_bytes(line('old'))
        feed.dispatch(self.db,'register',request)
        before=self.row()
        old=self.path.rename(self.path.with_suffix('.old'))
        self.path.symlink_to(old)
        with self.assertRaises(ValueError):
            feed.dispatch(self.db,'register',request)
        self.assertEqual(self.row(),before)
        self.path.unlink()
        self.path.write_bytes(line('one')+line('two'))
        result=feed.dispatch(self.db,'register',request)
        self.assertEqual(result['assets'][0]['status'],'수집 중')
        self.assertEqual(self.row()[:3],(self.path.stat().st_size,2,0))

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
        with self.failing_pread(4):  # tail, prefix, discard remainder, following chunk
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
