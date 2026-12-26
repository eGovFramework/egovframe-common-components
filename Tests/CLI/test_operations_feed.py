import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

import operations_feed as op
import public_notices as feeds
from service_snapshot import service


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)
        with patch.object(op,'ROOT',self.root/'store'):
            self.db=op.database()
        self.addCleanup(self.db.close)

    def test_reject_stale_observations_and_preserve_previous(self):
        info=dict(observed='2026-01-02T00:00:00+00:00',rows=[],assets=[],coverage='limited')
        with patch.object(op.service_snapshot,'snapshot',return_value=info):
            op.dispatch(self.db,'probe',{'role':'local'})
            info['observed']='2026-01-01T00:00:00+00:00'
            with self.assertRaises(ValueError):
                op.dispatch(self.db,'probe',{'role':'local'})
        self.assertIn('2026-01-02',op.dispatch(self.db,'host',{'role':'local'})['message'])
        self.assertNotIn('2026-01-02',op.dispatch(self.db,'host',{'role':'home'})['message'])

    def test_service_does_not_confuse_old_exit_or_nested_state_with_outage(self):
        output='\tstate = running\n\t\tstate = stopped\n\tlast exit code = 1\n'
        row=service('job','system',output,'')
        self.assertFalse(row['warning'])
        self.assertIn('직전 종료 1',row['detail'])
        self.assertTrue(service('job','system',output.replace('running','not running'),'')['warning'])
        self.assertEqual(service('job','system','\tstate = not running\n\tlast exit code = 0','StartInterval')['status'],'예약·대기')

    def test_revision_reopens_and_retains_prior_evidence(self):
        for title in ['수정 전','수정 후']:
            data={'source':'KISA','title':title+' CVE-2025-0001','url':'https://www.boho.or.kr/kr/bbs/view.do?nttId=42'}
            row=op.dispatch(self.db,'add',data)['rows'][0]
            op.dispatch(self.db,'add',data)
            if title=='수정 전':
                prior=row
                op.dispatch(self.db,'review',dict(row,verdict='영향 없음',note='버전 대조'))
        self.assertEqual('정정 · 재검토',row['status'])
        self.assertEqual(2,len(op.dispatch(self.db,'history',row)['rows']))
        with self.assertRaises(ValueError):
            op.dispatch(self.db,'review',dict(prior,verdict='검증 완료',note='구판'))
        self.assertEqual(1,len(feeds.listing(self.db,{'term':'cve-2025-0001'})))

    def test_evidence_tracks_corrections_but_preserves_personal_edits(self):
        with patch.object(op,'ROOT',self.root):
            info=dict(source='KISA',url='https://www.boho.or.kr/kr/?nttId=15',title='first')
            row=op.dispatch(self.db,'add',info)['rows'][0]
            path=Path(op.dispatch(self.db,'evidence',row)['message'])/(row['id']+'.md')
            op.dispatch(self.db,'add',dict(info,title='second'))
            self.assertIn('second',path.read_text())
            path.write_text('private')
            op.dispatch(self.db,'add',dict(info,title='third'))
            self.assertEqual('private',path.read_text())
            self.assertTrue(op.events(self.db))

    def test_public_source_bounds(self):
        for link in ('https://notboho.or.kr/', 'https://user@boho.or.kr/', 'https://boho.or.kr/?token=x'):
            with self.assertRaises(ValueError):
                feeds.normalize('KISA','안내',link)
        with self.assertRaises(ValueError):
            list(feeds.parse('JVN',b'<!DOCTYPE rss><rss></rss>'))
        atom=b'<feed><entry><title>A</title><link href="https://www.kb.cert.org/vuls/id/42"/></entry></feed>'
        self.assertEqual('A',next(feeds.parse('CERT/CC',atom))[3])

    def test_rate_limit_preserves_cursor_and_results(self):
        with patch.object(feeds,'fetch',return_value=json.dumps({'totalResults':2,'vulnerabilities':[{'cve':{'id':'CVE-2025-0002','lastModified':'today','vulnStatus':'New'}}]})):
            feeds.sync(self.db,'NVD')
        cursor=self.db.execute('select cursor from feeds').fetchone()[0]
        self.db.execute('update feeds set due=0')
        with patch.object(feeds,'fetch',side_effect=HTTPError('',429, 'limit',{},None)),self.assertRaises(ValueError):
            feeds.sync(self.db,'NVD')
        self.assertEqual(cursor,self.db.execute('select cursor from feeds').fetchone()[0])
        self.assertEqual(1,len(feeds.listing(self.db,{})))

    def test_partial_log_rotation_no_plaintext_or_duplicate(self):
        path=self.root/'test.log'
        path.write_text('{"event":"audit stopped private-value"}')
        op.dispatch(self.db,'register',dict(path=str(path),kind='audit',interval=60))
        self.assertFalse(op.events(self.db))
        with path.open('a') as f: f.write('\n')
        for _ in range(2): op.dispatch(self.db,'tick',{})
        self.assertEqual(1,op.events(self.db)[0]['count'])
        self.assertNotIn('private-value',''.join(self.db.iterdump()))
        path.rename(self.root/'old')
        path.write_text('other file\n')
        op.dispatch(self.db,'tick',{})
        self.assertIn('재등록',op.logs(self.db)[0]['status'])

    def test_ntfy_reconnect_does_not_reopen_acknowledged_message(self):
        data=dict(source='ntfy',key='1'*64,title='수신',urgent=True)
        op.dispatch(self.db,'record',data)
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        op.dispatch(self.db,'record',data)
        self.assertFalse(op.events(self.db,True))
        op.dispatch(self.db,'record',dict(data,key='2'*64))
        self.assertEqual(['ntfy.'+'2'*64],[row['id'] for row in op.events(self.db,True)])

    def test_event_ack_cannot_hide_newer_event(self):
        op.emit(self.db,'test','source','수집 실패')
        first=op.events(self.db)[0]
        op.emit(self.db,'test','source','수집 실패')
        op.dispatch(self.db,'ack',first)
        self.assertEqual(2,op.events(self.db,True)[0]['count'])
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        self.assertFalse(op.events(self.db,True))

    def test_country_rules(self):
        base=dict(address='::ffff:8.8.8.8',deny='8.8.8.0/24',permit='',countries='KR',blocked='')
        self.assertIn('차단',op.decide(dict(base,country='KR')))
        self.assertIn('허용',op.decide(dict(base,address='2606:4700:4700::1111',country='KR')))
        self.assertIn('별도 검토',op.decide(dict(base,address='192.168.2.1')))
        self.assertIn('차단',op.decide(dict(base,deny='',permit='8.8.8.8',until=1)))
        with self.assertRaises(ValueError): op.decide(dict(base,permit='8.8.8.8'))
        with self.assertRaises(ValueError): op.decide(dict(base,blocked='KR'))
