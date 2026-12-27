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

    def test_damaged_host_cache_is_read_only_until_a_newer_probe_repairs_it(self):
        role=dict(role='local')
        stamp='2026-01-02T00:00:00+00:00'
        row=dict(id='system/example',title='example',detail='',status='직전 오류',warning=True)
        fresh=dict(observed='2026-01-03T00:00:00+00:00',rows=[row],coverage='limited',assets=[])
        for damaged in ('{"private-value":','null',json.dumps(dict(fresh,observed=stamp,rows=[{}]))):
            with self.subTest(damaged=damaged):
                self.db.execute('INSERT OR REPLACE INTO hosts VALUES(?,?,?)',('local',stamp,damaged))
                cache=op.dispatch(self.db,'host',role)
                self.assertEqual(cache['rows'],[])
                self.assertIn('상태를 확인',cache['message'])
                self.assertNotIn('private-value',cache['message'])
                with patch.object(op.service_snapshot,'snapshot',return_value=dict(fresh,observed=stamp)):
                    with self.assertRaisesRegex(ValueError,'이전 시각'):
                        op.dispatch(self.db,'probe',role)
                self.assertEqual(self.db.execute('SELECT data FROM hosts').fetchone(),(damaged,))
                with patch.object(op.service_snapshot,'snapshot',return_value=fresh):
                    result=op.dispatch(self.db,'probe',role)
                self.assertEqual(result['rows'],[row])
                self.assertEqual(op.dispatch(self.db,'host',role),result)
                self.assertTrue(any(event['id'].startswith('local.') for event in op.events(self.db)))

    def test_bad_heartbeat_does_not_hide_events_or_block_refresh(self):
        op.emit(self.db,'service','failure','확인 필요')
        for value in ('oops',None,'9'*30):
            with self.subTest(value=value):
                op.put(self.db,'logCheck',value)
                result=op.dispatch(self.db,'events',{})
                self.assertEqual([r['id'] for r in result['rows']],['service.failure'])
                self.assertIn('오류',result['heartbeat'])
        result=op.dispatch(self.db,'tick',dict(background=True))
        self.assertIn('최근 확인',result['heartbeat'])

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
                op.dispatch(self.db,'review',dict(row,verdict='영향 없음',note='버전 대조',product='시험',version='2',response='미정',proof=''))
        self.assertEqual('정정 · 재검토',row['status'])
        self.assertEqual(2,len(op.dispatch(self.db,'history',row)['rows']))
        with self.assertRaises(ValueError):
            op.dispatch(self.db,'review',dict(prior,verdict='검증 완료',note='구판'))
        self.assertEqual(1,len(feeds.listing(self.db,{'term':'cve-2025-0001'})))

    def test_patch_requires_matching_kev_and_current_verification(self):
        data=dict(source='KISA',title='안내 CVE-2025-0001',url='https://boho.or.kr/kr/?nttId=33')
        row=op.dispatch(self.db,'add',data)['rows'][0]
        review=dict(row,verdict='영향 확인',product='배포본',version='2.0',note='대조',response='적용 대기',proof='')
        op.dispatch(self.db,'review',review)
        def group(scope):
            return feeds.listing(self.db,dict(scope=scope))
        self.assertEqual('2.0',group('패치 대기')[0]['patch']['version'])
        for ref in ('CVE-2025-00010','CVE-2025-0001'):
            op.dispatch(self.db,'add',dict(source='KEV',title=ref,url='https://cisa.gov/kev/'+ref))
            self.assertEqual(int(ref==data['title'].split()[1]),len(group('긴급 검토')))
        op.dispatch(self.db,'review',review)
        self.assertEqual([(True,1)],[(event['warning'],event['count']) for event in op.events(self.db)])
        self.assertNotIn('배포본',op.events(self.db)[0]['title'])
        verified=dict(review,response='검증 완료',proof='재시작 후 재검사',buildChecked=True,
                      restartChecked=True,serviceChecked=True,regressionChecked=True)
        with self.assertRaises(ValueError):
            op.dispatch(self.db,'review',dict(verified,serviceChecked=False))
        op.dispatch(self.db,'review',verified)
        self.assertFalse(op.events(self.db)[0]['warning'])
        self.assertFalse(group('긴급 검토'))
        self.assertEqual('재시작 후 재검사',group('검증 완료')[0]['patch']['proof'])
        op.dispatch(self.db,'add',dict(data,title='정정 CVE-2025-0001'))
        self.assertFalse(group('검증 완료'))
        self.assertEqual('재검증 필요',group('정정됨')[0]['patch']['response'])
        with self.assertRaises(ValueError):
            op.dispatch(self.db,'review',verified)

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

    def test_record_rejects_non_boolean_urgency_without_reopening(self):
        data=dict(source='test',key='one',title='일반 사건',urgent=False)
        row=op.dispatch(self.db,'record',data)['rows'][0]
        self.assertEqual('일반',row['status'])
        op.dispatch(self.db,'ack',row)
        for value in ('false',0,1,None,[]):
            with self.subTest(value=value),self.assertRaisesRegex(ValueError,'긴급'):
                op.dispatch(self.db,'record',dict(data,urgent=value))
        saved,=op.events(self.db)
        self.assertEqual(('확인함',1),(saved['status'],saved['count']))

    def test_invalid_delivery_does_not_partially_accept_batch(self):
        op.emit(self.db,'service','error','오류')
        op.claim_deliveries(self.db,['local'])
        receipt=dict(route='local',routes=['local'],counts={'service.error':1})
        for invalid in (dict(counts=None),dict(counts=[]),dict(routes='local'),
                        dict(counts={'service.error':True}),dict(counts={'service.error':'1'}),
                        dict(counts={'service.error':1,'other.error':2**63}),
                        dict(recoveryTickets={'service.error':None})):
            with self.subTest(invalid=invalid),self.assertRaisesRegex(ValueError,'알림|영수증'):
                op.dispatch(self.db,'delivered',dict(receipt,**invalid))
            self.assertEqual(['service.error'],[row['id'] for row in op.events(self.db,True)])
        op.dispatch(self.db,'delivered',receipt)
        self.assertFalse(op.events(self.db,True))

    def test_invalid_ack_keeps_event_and_pending_delivery(self):
        op.emit(self.db,'service','error','오류')
        row,=op.claim_deliveries(self.db,['local'])['local']
        for count in (True,False,'1',1.0,None,0,-1,2**63,10**24,[],{}):
            with self.subTest(count=count),self.assertRaisesRegex(ValueError,'누적 횟수'):
                op.dispatch(self.db,'ack',dict(row,count=count))
        self.assertEqual(op.events(self.db,True),[row])
        self.assertEqual(self.db.execute('SELECT event FROM delivery').fetchall(),[(row['id'],)])
        op.dispatch(self.db,'ack',row)
        self.assertFalse(op.events(self.db,True))
        self.assertFalse(self.db.execute('SELECT event FROM delivery').fetchall())

    def test_exhausted_count_preserves_delivery_and_can_still_be_acknowledged(self):
        req=dict(source="service",key="error",urgent=False,title="대기")
        op.dispatch(self.db,"record",req)
        self.db.execute("UPDATE events SET total=?",(2**63-2,))
        op.dispatch(self.db,"record",req)
        row,=op.claim_deliveries(self.db,["local"])["local"]
        self.assertEqual(row["count"],2**63-1)
        with self.assertRaisesRegex(ValueError,"누적 횟수"):
            op.dispatch(self.db,"record",dict(req,title="새 알림",urgent=True))
        self.assertEqual(op.events(self.db,True),[row])
        self.assertEqual(self.db.execute("SELECT event FROM delivery").fetchall(),[(row["id"],)])
        op.dispatch(self.db,"ack",row)
        self.assertFalse(op.events(self.db,True))

    def test_event_ack_cannot_hide_newer_event(self):
        op.emit(self.db,'test','source','수집 실패')
        first=op.events(self.db)[0]
        op.emit(self.db,'test','source','수집 실패')
        op.dispatch(self.db,'ack',first)
        self.assertEqual(2,op.events(self.db,True)[0]['count'])
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        self.assertFalse(op.events(self.db,True))

    def test_background_collects_registered_log_without_feed_fetch(self):
        path=self.root/'audit.jsonl'
        path.write_bytes(b'')
        op.dispatch(self.db,'register',dict(path=str(path),kind='audit',interval=60))
        op.put(self.db,'watch.NVD','1')
        path.write_text('{"event":"audit stopped","account":"private-value"}\n')
        with patch.object(feeds,'fetch',side_effect=AssertionError('network')):
            result=op.dispatch(self.db,'tick',dict(background=True,routes=['ntfy']))
        self.assertEqual([True],[item['warning'] for item in result['deliveries']['ntfy']])
        self.assertNotIn('private-value',json.dumps(result))
        self.assertIn('백그라운드',op.monitoring_status(self.db))
        op.put(self.db,'logCheck','1')
        self.assertIn('수집 지연',op.monitoring_status(self.db))

    def test_failed_path_retries_without_echo_or_resending_local(self):
        routes=['local','ntfy']
        op.emit(self.db,'service','error','오류')
        op.emit(self.db,'ntfy','inbound','수신')
        with patch.object(op.time,'time',return_value=1000) as clock:
            batch=op.claim_deliveries(self.db,routes)
            self.assertEqual(['service.error'],[x['id'] for x in batch['ntfy']])
            op.dispatch(self.db,'delivered',dict(routes=routes,route='local',
                        counts={x['id']:x['count'] for x in batch['local']}))
            self.assertEqual({},op.claim_deliveries(self.db,routes))
            for now in (1060,1360):
                clock.return_value=now
                self.assertEqual(['ntfy'],list(op.claim_deliveries(self.db,routes)))
            clock.return_value=1660
            self.assertFalse(op.claim_deliveries(self.db,routes))
            self.assertEqual(1,op.dispatch(self.db,'events',{})['deferred'])
            op.put(self.db,'logCheck',str(1660))
            self.db.commit()
            plan=op.dispatch(self.db,'recovery-plan',dict(kind='delivery-retry',route='ntfy'))
            plan['approval']=dict(confirmed=True,scope=plan['scopeHash'])
            self.assertEqual('applied',op.dispatch(self.db,'recovery-apply',plan)['status'])
            batch=op.claim_deliveries(self.db,routes)
            self.assertEqual(['ntfy'],list(batch))
            op.dispatch(self.db,'delivered',dict(route='ntfy',routes=routes,counts={'service.error':1},
                                                  recoveryTickets={'service.error':batch['ntfy'][0]['recoveryTicket']}))
            self.assertEqual([],op.events(self.db,True))

    def test_old_receipt_cannot_suppress_escalation_or_reopened_event(self):
        request=dict(routes=['local'],route='local',counts={'log.a':1})
        op.emit(self.db,'log','a','무활동',False)
        op.claim_deliveries(self.db,['local'])
        op.emit(self.db,'log','a','중단',True)
        op.dispatch(self.db,'delivered',request)
        newer=op.claim_deliveries(self.db,['local'])['local'][0]
        self.assertEqual(2,newer['count'])
        op.dispatch(self.db,'ack',newer)
        op.emit(self.db,'log','a','다시 중단',True)
        self.assertEqual(3,op.claim_deliveries(self.db,['local'])['local'][0]['count'])

    def test_policy_rejects_invalid_fields_before_evaluation(self):
        base=dict(address='8.8.8.8',deny='',permit='',countries='',blocked='')
        for field in (*base,'country','defaultDeny','until'):
            with self.subTest(field=field),self.assertRaisesRegex(ValueError,'주소'):
                op.dispatch(self.db,'policy',dict(base,**{field:None}))

    def test_multicast_and_site_local_are_not_public_policy_exceptions(self):
        for ip in ('ff02::1','ff0e::1','224.0.0.1','239.255.255.255','::ffff:224.0.0.1','fec0::1','feff::1'):
            with self.subTest(ip=ip):
                rule=dict(address=ip,deny='',permit='224.0.0.0/4,ff00::/8,fec0::/10',until=2**40,
                          countries='KR',country='KR',blocked='')
                self.assertIn('별도 검토',op.dispatch(self.db,'policy',rule)['message'])
                self.assertTrue(op.decide(dict(rule,deny=rule['permit'],permit='')).startswith('차단'))

    def test_mapped_ipv4_rules_match_both_forms_and_detect_cross_family_overlap(self):
        base=dict(address='::ffff:8.8.8.8',deny='',permit='',countries='',blocked='',defaultDeny=False)
        for address in ('8.8.8.8','::ffff:8.8.8.8'):
            for network in ('8.8.8.8/32','::ffff:8.8.8.8/128','::ffff:808:800/120','::ffff:0:0/96'):
                with self.subTest(address=address,network=network):
                    rule=dict(base,address=address,deny=network)
                    self.assertIn('차단 · 명시',op.dispatch(self.db,'policy',rule)['message'])
                    exception=dict(rule,deny='',permit=network,until=2**40,defaultDeny=True)
                    self.assertIn('허용 · 기한 내',op.decide(exception))
        subnet=dict(base,deny='::ffff:8.8.8.0/120')
        self.assertIn('허용 · 기본',op.decide(dict(subnet,address='8.8.9.0')))
        for deny,permit in [('::ffff:8.8.8.0/120','8.8.8.8'),('8.8.8.0/24','::ffff:8.8.8.8')]:
            with self.subTest(deny=deny),self.assertRaisesRegex(ValueError,'겹칩니다'):
                op.decide(dict(base,deny=deny,permit=permit))
        for network in ('::fffe:0:0/95','::/0','::ffff:8.8.8.8/120'):
            with self.subTest(network=network),self.assertRaises(ValueError):
                op.decide(dict(base,permit=network,until=2**40))

    def test_country_rules(self):
        base=dict(address='::ffff:8.8.8.8',deny='8.8.8.0/24',permit='',countries='KR',blocked='')
        self.assertIn('차단',op.decide(dict(base,country='KR')))
        self.assertIn('허용',op.decide(dict(base,address='2606:4700:4700::1111',country='KR')))
        self.assertIn('별도 검토',op.decide(dict(base,address='192.168.2.1')))
        self.assertIn('차단',op.decide(dict(base,deny='',permit='8.8.8.8',until=1)))
        with self.assertRaises(ValueError): op.decide(dict(base,permit='8.8.8.8'))
        with self.assertRaises(ValueError): op.decide(dict(base,blocked='KR'))
