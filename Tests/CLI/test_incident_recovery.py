import datetime
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

import incident_recovery as rec
import operations_feed as op

NOW=1_800_000_000
EVENT='service.error'


class FlakyCommit:
    """Connection whose first commit fails: the caller cannot know whether the change was stored."""
    def __init__(self,db):
        self.db=db
        self.broken=True

    def __getattr__(self,name):
        return getattr(self.db,name)

    def commit(self):
        if self.broken:
            self.broken=False
            raise sqlite3.OperationalError('disk I/O error')
        return self.db.commit()


class Recovery(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        with patch.object(op,'ROOT',Path(self.temp.name)/'store'):
            self.db=op.database()
        self.addCleanup(self.db.close)
        self.now=NOW
        clock=patch.object(rec.time,'time',side_effect=lambda:self.now)
        clock.start()
        self.addCleanup(clock.stop)
        op.put(self.db,'logCheck',str(NOW-10))
        op.put(self.db,'logWorker','앱')
        self.db.commit()

    def defer(self,event=EVENT,route='ntfy',attempts=3):
        source,key=event.split('.',1)
        if not self.db.execute('SELECT 1 FROM events WHERE id=?',(event,)).fetchone():
            op.emit(self.db,source,key,'오류')
        self.db.execute('INSERT OR REPLACE INTO delivery VALUES(?,?,?,?,0)',(event,route,attempts,self.now-1))
        self.db.commit()

    def rows(self):
        return self.db.execute('SELECT event,route,attempts,due,accepted FROM delivery ORDER BY event,route').fetchall()

    def dump(self):
        return '\n'.join(self.db.iterdump())

    def receipts(self):
        return self.db.execute('SELECT count(*) FROM recovery_receipts').fetchone()[0]

    def plan(self,**extra):
        data=dict(kind=rec.KIND,role='local',route='ntfy')
        data.update(extra)
        return rec.dispatch(self.db,'recovery-plan',data)

    def request(self,plan,confirm=True,**over):
        data=dict(kind=plan['kind'],route=plan['route'],role=plan['role'],ticket=plan['ticket'],revision=plan['revision'],
                  scopeHash=plan['scopeHash'],expiresAt=plan['expiresAt'],approval=dict(confirmed=confirm,scope=plan['scopeHash']))
        data.update(over)
        return data

    def apply(self,plan,confirm=True,**over):
        return rec.dispatch(self.db,'recovery-apply',self.request(plan,confirm,**over))

    def lookup(self,plan,**extra):
        return rec.dispatch(self.db,'recovery-lookup',dict(ticket=plan['ticket'],**extra))


class CauseReport(Recovery):
    def log(self,key,kind,seen,status,checked):
        self.db.execute("INSERT INTO logs VALUES(?,?,?,?,0,?,?,5,0,300)",(key,'/private/'+key+'.log',kind,'1:'+key,NOW-1000,seen))
        op.put(self.db,'status.'+key,status)
        op.put(self.db,'checked.'+key,str(checked))
        self.db.commit()

    def test_quiet_source_stopped_collector_and_failed_delivery_are_separate(self):
        self.log('q1','syslog',NOW-900,rec.QUIET,NOW-20)
        self.log('c1','audit',NOW-700,'접근 제한·연결 끊김',NOW-500)
        self.defer()
        report=rec.dispatch(self.db,'incident-report',{})
        by={c['id']:c for c in report['causes']}
        self.assertEqual({'quiet.q1','collector.c1','delivery.ntfy'},set(by))
        self.assertEqual(['quiet','collector','delivery'],[by[k]['category'] for k in ('quiet.q1','collector.c1','delivery.ntfy')])
        self.assertEqual(NOW-900,by['quiet.q1']['observedAt'])
        self.assertEqual(NOW-500,by['collector.c1']['observedAt'])
        self.assertTrue(by['delivery.ntfy']['recovery']['available'])
        self.assertTrue(by['quiet.q1']['diagnosisOnly'] and by['collector.c1']['diagnosisOnly'])
        self.assertIsNone(by['quiet.q1']['recovery'])
        self.assertTrue(all(c['basis'] and c['evidence'] for c in report['causes']))
        self.assertNotIn('/private',json.dumps(report,ensure_ascii=False))

    def test_report_is_read_only(self):
        self.log('q1','syslog',NOW-900,rec.QUIET,NOW-20)
        self.defer()
        before=self.dump()
        rec.dispatch(self.db,'incident-report',{})
        self.assertEqual(before,self.dump())

    def test_stale_collector_holds_back_quiet_verdict_and_recovery(self):
        self.log('q1','syslog',NOW-900,rec.QUIET,NOW-20)
        self.defer()
        op.put(self.db,'logCheck',str(NOW-1000))
        self.db.commit()
        report=rec.dispatch(self.db,'incident-report',{})
        by={c['id']:c for c in report['causes']}
        self.assertIn('collector.worker',by)
        self.assertNotIn('quiet.q1',by)
        self.assertTrue(any('판단을 보류' in line for line in by['collector.worker']['evidence']))
        offer=by['delivery.ntfy']['recovery']
        self.assertFalse(offer['available'])
        self.assertTrue(offer['reasons'])

    def test_service_protection_and_external_are_diagnosis_only(self):
        snap=dict(observed='2026-01-02T00:00:00+00:00',coverage='제한',
                  rows=[dict(id='gui/x',title='x',status='직전 오류',warning=True,detail='')],
                  assets=[dict(id='방화벽',title='방화벽',status='disabled',detail='',warning=True),
                          dict(id='0',title='앱',status='1',detail='',warning=False)])
        self.db.execute('INSERT INTO hosts VALUES(?,?,?)',('local',snap['observed'],json.dumps(snap)))
        self.db.execute('INSERT INTO hosts VALUES(?,?,?)',('home',snap['observed'],json.dumps(dict(snap,assets=[]))))
        op.emit(self.db,'feed','a'*16,'공개 보안공지 수집 지연',False)
        self.db.commit()
        report=rec.dispatch(self.db,'incident-report',{})
        by={c['id']:c for c in report['causes']}
        self.assertEqual({'service.local','protection.local','service.home','external.feed'},set(by))
        for cause in by.values():
            self.assertTrue(cause['diagnosisOnly'])
            self.assertIsNone(cause['recovery'])
            self.assertTrue(cause['reason'])
        when=int(datetime.datetime(2026,1,2,tzinfo=datetime.timezone.utc).timestamp())
        self.assertEqual(when,by['service.local']['observedAt'])

    def test_damaged_hosts_do_not_hide_adjacent_observations_or_create_incidents(self):
        stamp='2026-10-01T00:00:00+00:00'
        row=dict(id='gui/task',title='task',status='직전 오류',warning=True,detail='')
        snap=dict(observed=stamp,coverage='제한',rows=[row])
        for role,observed in (('brain',stamp),('local','2026-10-01T00:00:00Z')):
            self.db.execute('INSERT INTO hosts VALUES(?,?,?)',(role,observed,json.dumps(dict(snap,observed=observed))))
        when=int(datetime.datetime(2026,10,1,tzinfo=datetime.timezone.utc).timestamp())
        damaged={
            'null':None,
            'nested':'['*1500+']'*1500,
            'warning':json.dumps(dict(snap,rows=[dict(row,warning='false',status='정상')])),
            'assets':json.dumps(dict(snap,assets=[dict(row,id='방화벽',warning=1)])),
            'detail':json.dumps(dict(snap,rows=[dict(row,detail=[])])),
            'mismatch':json.dumps(dict(snap,observed='2026-10-02T00:00:00Z')),
        }
        for case,raw in damaged.items():
            self.db.execute('INSERT OR REPLACE INTO hosts VALUES(?,?,?)',('home',stamp,raw))
            for action in ('incident-report','recovery-export'):
                with self.subTest(case=case,action=action):
                    result=op.dispatch(self.db,action,{})
                    report=json.loads(result['text'])['report'] if action=='recovery-export' else result
                    self.assertEqual({'service.brain':when,'service.local':when},
                                     {cause['id']:cause['observedAt'] for cause in report['causes']})

    def test_export_is_redacted_and_read_only(self):
        self.log('c1','audit',NOW-700,'접근 제한·연결 끊김',NOW-500)
        path=Path(self.temp.name)/'private-name'/'secret.log'
        self.db.execute('UPDATE logs SET path=?',(str(path),))
        self.db.commit()
        before=self.dump()
        out=rec.dispatch(self.db,'recovery-export',{})
        self.assertEqual(before,self.dump())
        self.assertNotIn('private-name',out['text'])
        self.assertNotIn(path.name,out['text'])
        self.assertTrue(out['filename'].startswith('incident-') and out['filename'].endswith('.json'))
        body=json.loads(out['text'])
        self.assertEqual('maru-incident-report/1',body['format'])
        self.assertEqual(['collector.c1'],[c['id'] for c in body['report']['causes']])


class Review(Recovery):
    def test_review_writes_nothing_and_shows_before_and_after(self):
        self.defer()
        before=self.dump()
        plan=self.plan()
        self.assertEqual(before,self.dump())
        self.assertEqual('ready',plan['status'])
        self.assertEqual(1,plan['count'])
        self.assertEqual(EVENT,plan['diff'][0]['event'])
        self.assertEqual({'target','change','before','after','recovery'},set(plan['rehearsal']))
        self.assertRegex(plan['ticket'],'^[0-9a-f]{32}$')
        self.assertNotIn('_pairs',plan)
        self.assertEqual(self.now+rec.LIFETIME,plan['expiresAt'])

    def test_nothing_to_recover_and_malformed_requests(self):
        self.assertEqual('nothing',self.plan()['status'])
        with self.assertRaises(ValueError) as caught:
            rec.dispatch(self.db,'recovery-plan',dict(kind='firewall'))
        self.assertFalse(str(caught.exception)[0].isascii())
        with self.assertRaises(ValueError):
            self.plan(route='ftp')
        with self.assertRaises(ValueError):
            rec.dispatch(self.db,'recovery-apply',dict(ticket='not-a-ticket'))
        with self.assertRaises(ValueError):
            rec.dispatch(self.db,'recovery-plan',[])

    def assert_blocked(self,code,**extra):
        plan=self.plan(**extra)
        self.assertEqual('blocked',plan['status'])
        self.assertIn(code,[b['code'] for b in plan['blockers']])
        before=(self.rows(),self.dump())
        out=self.apply(plan)
        self.assertEqual('blocked',out['status'])
        self.assertEqual(before,(self.rows(),self.dump()))

    def test_remote_device_is_diagnosis_only(self):
        self.defer()
        self.assert_blocked('remote-diagnosis-only',role='home')

    def test_stopped_collector_blocks(self):
        self.defer()
        op.put(self.db,'logCheck',str(NOW-1000))
        self.db.commit()
        self.assert_blocked('collector-stale')

    def test_unreachable_management_path_blocks(self):
        self.defer()
        with patch.object(rec,'_writable',return_value=False):
            self.assert_blocked('management-path')

    def test_missing_backup_blocks(self):
        self.defer()
        with patch.object(rec,'_backup_ready',return_value=False):
            self.assert_blocked('backup-missing')

    def test_missing_prior_version_blocks(self):
        self.defer()
        self.db.execute('DROP TRIGGER forget_delivery')
        self.db.execute('DELETE FROM events WHERE id=?',(EVENT,))
        self.db.commit()
        self.assert_blocked('no-prior-version')

    def test_unconfirmed_earlier_receipt_blocks_a_new_review(self):
        self.defer()
        rec._insert(self.db,'a'*32,'started',self.now)
        self.db.commit()
        self.assert_blocked('unconfirmed-receipt')

    def test_other_route_in_flight_blocks(self):
        self.defer()
        self.defer(route='local',attempts=1)
        self.assert_blocked('delivery-in-flight')


class Apply(Recovery):
    def setUp(self):
        super().setUp()
        self.defer()
        self.db.execute('INSERT INTO delivery VALUES(?,?,1,?,1)',(EVENT,'local',self.now))
        self.db.commit()
        self.local=(EVENT,'local',1,self.now,1)

    def test_every_approval_defect_is_refused_without_writing(self):
        plan=self.plan()
        before=self.dump()
        for approval in (dict(confirmed=False,scope=plan['scopeHash']),dict(confirmed='true',scope=plan['scopeHash']),
                         dict(confirmed=True,scope='f'*32),dict(confirmed=True),None):
            out=rec.dispatch(self.db,'recovery-apply',dict(self.request(plan),approval=approval))
            self.assertEqual('needs-approval',out['status'])
        self.assertEqual(before,self.dump())

    def test_tampered_binding_is_invalid(self):
        plan=self.plan()
        before=self.dump()
        for over in (dict(revision='f'*32),dict(scopeHash='f'*32),dict(expiresAt=plan['expiresAt']+1),dict(route='local')):
            self.assertEqual('invalid',self.apply(plan,**over)['status'])
        self.assertEqual(before,self.dump())

    def test_applies_once_verifies_and_resolves_only_after_acceptance(self):
        plan=self.plan()
        out=self.apply(plan)
        self.assertEqual('applied',out['status'],out)
        self.assertEqual('applied',out['receipt']['state'])
        self.assertTrue(all(c['ok'] for c in out['checks']))
        self.assertEqual([self.local],self.rows())
        self.assertEqual('duplicate',self.apply(plan)['status'])
        self.assertEqual([self.local],self.rows())
        self.assertEqual(1,self.receipts())
        # Applying is not resolving: the receipt stays open until a real acceptance is recorded.
        self.assertEqual('applied',self.lookup(plan)['status'])
        batch=op.claim_deliveries(self.db,['ntfy'])
        self.assertEqual([EVENT],[item['id'] for item in batch['ntfy']])
        self.assertEqual('applied',self.lookup(plan)['status'])
        op.dispatch(self.db,'delivered',dict(route='ntfy',routes=['ntfy'],counts={EVENT:1},
                                              recoveryTickets={EVENT:batch['ntfy'][0]['recoveryTicket']}))
        done=self.lookup(plan)
        self.assertEqual('resolved',done['status'])
        self.assertTrue(all(c['ok'] for c in done['receipt']['checks']))
        self.assertEqual('duplicate',self.apply(plan)['status'])

    def test_acceptance_with_a_stopped_collector_is_not_resolved(self):
        plan=self.plan()
        self.apply(plan)
        batch=op.claim_deliveries(self.db,['ntfy'])
        op.dispatch(self.db,'delivered',dict(route='ntfy',routes=['ntfy'],counts={EVENT:1},
                                              recoveryTickets={EVENT:batch['ntfy'][0]['recoveryTicket']}))
        self.now+=1000
        self.assertEqual('applied',self.lookup(plan)['status'])
        op.put(self.db,'logCheck',str(self.now))
        self.assertEqual('resolved',self.lookup(plan)['status'])

    def test_retry_that_fails_again_is_reported_not_resolved(self):
        plan=self.plan()
        self.apply(plan)
        for step in (0,60,300):
            self.now+=step
            op.claim_deliveries(self.db,['ntfy'])
        out=self.lookup(plan)
        self.assertEqual('failed',out['status'])
        self.assertIn('해결되지 않았습니다',out['message'])

    def test_acknowledged_event_is_closed_not_resolved(self):
        plan=self.plan()
        self.apply(plan)
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        self.assertEqual('closed',self.lookup(plan)['status'])

    def test_state_change_after_review_applies_nothing_and_offers_a_new_diff(self):
        plan=self.plan()
        self.defer(event='service.other')
        before=self.rows()
        out=self.apply(plan)
        self.assertEqual('stale',out['status'])
        self.assertEqual(2,out['plan']['count'])
        self.assertNotEqual(plan['ticket'],out['plan']['ticket'])
        self.assertEqual(before,self.rows())
        self.assertEqual(0,self.receipts())

    def test_acknowledged_target_is_gone(self):
        plan=self.plan()
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        self.db.commit()
        out=self.apply(plan)
        self.assertEqual('stale',out['status'])
        self.assertEqual('nothing',out['plan']['status'])

    def test_expired_review_is_not_applied(self):
        plan=self.plan()
        before=self.rows()
        self.now+=rec.LIFETIME+1
        out=self.apply(plan)
        self.assertEqual('expired',out['status'])
        self.assertEqual(before,self.rows())
        self.assertEqual(0,self.receipts())

    def test_failed_verification_keeps_the_old_state_and_burns_the_ticket(self):
        before=self.rows()
        plan=self.plan()
        bad=(False,[rec._check('재시도 대상 선별',False,'시험 주입')])
        with patch.object(rec,'_verify_applied',return_value=bad):
            out=self.apply(plan)
        self.assertEqual('rolled_back',out['status'])
        self.assertEqual('rolled_back',out['receipt']['state'])
        self.assertEqual(before,self.rows())
        self.assertEqual('duplicate',self.apply(plan)['status'])
        self.assertEqual(before,self.rows())

    def test_storage_error_changes_nothing(self):
        before=self.rows()
        plan=self.plan()
        with patch.object(rec,'_verify_applied',side_effect=sqlite3.OperationalError('disk I/O error')):
            out=self.apply(plan)
        self.assertEqual('failed',out['status'])
        self.assertEqual(before,self.rows())
        self.assertEqual(0,self.receipts())

    def test_unknown_commit_result_is_fenced_and_never_rerun(self):
        before=self.rows()
        plan=self.plan()
        out=rec.apply(FlakyCommit(self.db),self.request(plan),self.now)
        self.assertEqual('unknown',out['status'])
        self.assertEqual(before,self.rows())
        fence=self.lookup(plan,revision=plan['revision'],scopeHash=plan['scopeHash'],expiresAt=plan['expiresAt'],fence=True)
        self.assertEqual('fenced',fence['status'])
        self.assertEqual('duplicate',self.apply(plan)['status'])
        self.assertEqual(before,self.rows())

    def test_lost_response_is_answered_from_the_receipt(self):
        plan=self.plan()
        self.apply(plan)
        after=self.rows()
        out=self.lookup(plan,fence=True)
        self.assertEqual('applied',out['status'])
        self.assertEqual('duplicate',self.apply(plan)['status'])
        self.assertEqual(after,self.rows())

    def test_lookup_without_receipt_is_read_only_and_explains_expiry(self):
        plan=self.plan()
        before=self.dump()
        first=self.lookup(plan,expiresAt=plan['expiresAt'])
        self.assertEqual('none',first['status'])
        self.assertNotIn('만료',first['message'])
        self.now+=rec.LIFETIME+1
        later=self.lookup(plan,expiresAt=plan['expiresAt'])
        self.assertEqual('none',later['status'])
        self.assertIn('만료',later['message'])
        self.assertEqual(before,self.dump())

    def test_started_receipt_is_cleared_only_when_state_is_unchanged(self):
        plan=self.plan()
        snapshot=[dict(event=EVENT,route='ntfy',attempts=3,due=self.now-1,accepted=0)]
        rec._insert(self.db,'b'*32,'started',self.now,revision=plan['revision'],scope=plan['scopeHash'],
                    snapshot=json.dumps(snapshot),digest=rec._digest(snapshot))
        rec._insert(self.db,'c'*32,'started',self.now,revision='f'*32,scope='x',
                    snapshot=json.dumps(snapshot),digest=rec._digest(snapshot))
        self.db.commit()
        self.assertEqual('not_applied',rec.dispatch(self.db,'recovery-lookup',dict(ticket='b'*32))['status'])
        unclear=rec.dispatch(self.db,'recovery-lookup',dict(ticket='c'*32))
        self.assertEqual('started',unclear['status'])
        self.assertIn('재실행하지 않습니다',unclear['message'])


class Rollback(Recovery):
    def setUp(self):
        super().setUp()
        self.defer()
        self.original=self.rows()
        self.plan_=self.plan()
        self.assertEqual('applied',self.apply(self.plan_)['status'])
        self.approval=dict(confirmed=True,scope=self.plan_['scopeHash'])

    def rollback(self,approval):
        return rec.dispatch(self.db,'recovery-rollback',dict(ticket=self.plan_['ticket'],approval=approval))

    def test_restores_saved_values_after_separate_approval(self):
        self.assertEqual('needs-approval',self.rollback(dict(confirmed=False,scope=self.plan_['scopeHash']))['status'])
        self.assertEqual('needs-approval',self.rollback(dict(confirmed=True,scope='f'*32))['status'])
        self.assertNotEqual(self.original,self.rows())
        done=self.rollback(self.approval)
        self.assertEqual('rolled_back',done['status'],done)
        self.assertEqual(self.original,self.rows())
        self.assertEqual('not-rollbackable',self.rollback(self.approval)['status'])
        self.assertEqual('duplicate',self.apply(self.plan_)['status'])

    def test_refused_once_the_retry_has_started(self):
        op.claim_deliveries(self.db,['ntfy'])
        self.db.commit()
        rows=self.rows()
        self.assertEqual('stale',self.rollback(self.approval)['status'])
        self.assertEqual(rows,self.rows())

    def test_refused_when_the_saved_copy_is_damaged(self):
        self.db.execute('UPDATE recovery_receipts SET snapshot=? WHERE ticket=?',('[]',self.plan_['ticket']))
        self.db.commit()
        rows=self.rows()
        out=self.rollback(self.approval)
        self.assertEqual('blocked',out['status'])
        self.assertEqual(rows,self.rows())


class ReceiptScope(Recovery):
    def release(self,route='ntfy'):
        plan=self.plan(route=route)
        self.assertEqual('ready',plan['status'],plan)
        self.assertEqual('applied',self.apply(plan)['status'])
        return plan

    def retry_three_times(self,route='ntfy'):
        for step in (0,60,300):
            self.now+=step
            batch=op.dispatch(self.db,'tick',dict(background=True,routes=[route]))
            self.assertEqual([EVENT],[item['id'] for item in batch['deliveries'][route]])
        self.now+=300
        op.put(self.db,'logCheck',str(self.now))
        self.db.commit()

    def undo(self,plan):
        return op.dispatch(self.db,'recovery-rollback',self.request(plan))['status']

    def accept(self,route,**extra):
        op.dispatch(self.db,'delivered',dict(route=route,routes=[route],counts={EVENT:1},**extra))

    def test_old_rollback_cannot_undo_a_second_release_before_lookup(self):
        self.defer()
        first=self.release()
        self.retry_three_times()
        latest=self.rows()
        second=self.release()
        self.assertEqual('stale',self.undo(first))
        self.assertEqual([],self.rows())
        self.assertEqual('duplicate',self.apply(first)['status'])
        self.assertEqual('rolled_back',self.undo(second))
        self.assertEqual(latest,self.rows())
        self.assertEqual('failed',self.lookup(first)['status'])
        self.assertEqual('not-rollbackable',self.undo(second))

    def test_late_or_duplicate_receipts_do_not_cross_generations(self):
        self.defer()
        first=self.release()
        self.retry_three_times()
        second=self.release()
        batch=op.claim_deliveries(self.db,['ntfy'])
        self.assertEqual(second['ticket'],batch['ntfy'][0]['recoveryTicket'])
        for tickets in ({EVENT:first['ticket']},{}):
            self.accept('ntfy',recoveryTickets=tickets)
            self.assertEqual('applied',self.lookup(second)['status'])
        self.accept('ntfy',recoveryTickets={EVENT:second['ticket']})
        self.accept('ntfy',recoveryTickets={EVENT:second['ticket']})
        self.assertEqual([],self.rows())
        self.assertEqual('failed',self.lookup(first)['status'])
        self.assertEqual('resolved',self.lookup(second)['status'])
        self.assertEqual('failed',self.apply(first)['receipt']['state'])

    def test_untagged_callback_cannot_consume_a_newer_retry(self):
        self.defer()
        first=self.release()
        self.retry_three_times()
        second=self.release()
        item=op.claim_deliveries(self.db,['ntfy'])['ntfy'][0]
        active=self.rows()
        self.accept('ntfy')
        self.assertEqual(active,self.rows())
        self.assertEqual([EVENT],[row['id'] for row in op.events(self.db,True)])
        self.assertEqual('applied',self.lookup(second)['status'])
        self.accept('ntfy',recoveryTickets={EVENT:item['recoveryTicket']})
        self.assertEqual('failed',self.lookup(first)['status'])
        self.assertEqual('resolved',self.lookup(second)['status'])

    def test_legacy_receipt_without_route_evidence_cannot_inherit_success_or_rollback(self):
        self.defer()
        old=self.release()
        self.db.execute('DELETE FROM recovery_targets')
        self.db.commit()
        self.assertEqual('stale',self.undo(old))
        op.claim_deliveries(self.db,['local'])
        self.accept('local')
        self.assertEqual([],op.events(self.db,True))
        result=self.lookup(old)
        self.assertNotEqual('resolved',result['status'])
        self.assertIn('경로별 접수 기록',result['message'])

    def test_identical_same_second_hold_still_requires_a_fresh_review(self):
        self.defer()
        original=self.rows()
        older_review=self.plan(route='')
        first=self.release()
        self.assertEqual('rolled_back',self.undo(first))
        self.assertEqual(original,self.rows())
        self.assertEqual('stale',self.apply(older_review)['status'])
        second=self.release()
        self.assertNotEqual(first['ticket'],second['ticket'])
        self.assertEqual('duplicate',self.apply(first)['status'])
        self.assertEqual('rolled_back',self.undo(second))
        self.assertEqual(original,self.rows())

    def test_other_route_cannot_resolve_a_release_and_does_not_repeat(self):
        self.defer()
        plan=self.release()
        self.assertIn('local',op.claim_deliveries(self.db,['local']))
        self.accept('local')
        check=self.lookup(plan)
        self.assertEqual('applied',check['status'])
        self.assertIn('접수 0 · 대기 1',check['receipt']['checks'][0]['text'])
        batch=op.claim_deliveries(self.db,['local','ntfy'])
        self.assertEqual(['ntfy'],list(batch))
        self.accept('ntfy',recoveryTickets={EVENT:batch['ntfy'][0]['recoveryTicket']})
        self.assertEqual('resolved',self.lookup(plan)['status'])

    def test_two_released_routes_need_two_distinct_acceptances(self):
        self.defer(route='local')
        self.defer()
        both=self.release('')
        self.assertEqual(2,both['count'])
        batch=op.claim_deliveries(self.db,['local'])
        tickets={EVENT:batch['local'][0]['recoveryTicket']}
        self.accept('local',recoveryTickets=tickets)
        self.accept('local',recoveryTickets=tickets)
        partial=self.lookup(both)
        self.assertEqual('applied',partial['status'])
        self.assertIn('접수 1 · 대기 1',partial['receipt']['checks'][0]['text'])
        self.assertFalse(partial['receipt']['checks'][0]['ok'])
        checks={c['name']:c['ok'] for c in partial['receipt']['checks']}
        self.assertTrue(checks['macOS 알림 접수'])
        self.assertFalse(checks['ntfy 접수'])
        batch=op.claim_deliveries(self.db,['local','ntfy'])
        self.assertEqual(['ntfy'],list(batch))
        self.accept('ntfy',recoveryTickets={EVENT:batch['ntfy'][0]['recoveryTicket']})
        self.assertEqual([],self.rows())
        done=self.lookup(both)
        self.assertEqual('resolved',done['status'])
        self.assertIn('접수 2 · 대기 0',done['receipt']['checks'][0]['text'])

    def test_partial_overlap_invalidates_only_the_old_scope(self):
        self.defer(route='local')
        self.defer()
        both=self.release('')
        self.retry_three_times()
        newer=self.release()
        self.assertEqual('stale',self.undo(both))
        self.assertEqual([],self.rows())
        batch=op.claim_deliveries(self.db,['local','ntfy'])
        self.accept('local',recoveryTickets={EVENT:batch['local'][0]['recoveryTicket']})
        self.accept('ntfy',recoveryTickets={EVENT:batch['ntfy'][0]['recoveryTicket']})
        self.assertEqual('resolved',self.lookup(newer)['status'])
        older=self.lookup(both)
        self.assertEqual('failed',older['status'])
        self.assertIn('접수 1 · 대기 0 · 재실패 1',older['receipt']['checks'][0]['text'])

    def test_disjoint_releases_do_not_invalidate_each_other(self):
        self.defer(route='local')
        self.defer()
        original=self.rows()
        first=self.release('local')
        second=self.release()
        self.assertEqual('rolled_back',self.undo(first))
        self.assertEqual('rolled_back',self.undo(second))
        self.assertEqual(original,self.rows())

    def test_reopened_event_acceptance_does_not_resolve_prior_generation(self):
        self.defer()
        plan=self.release()
        op.dispatch(self.db,'ack',op.events(self.db)[0])
        op.emit(self.db,'service','error','재발')
        row=op.claim_deliveries(self.db,['ntfy'])['ntfy'][0]
        self.assertEqual(2,row['count'])
        self.assertNotIn('recoveryTicket',row)
        op.dispatch(self.db,'delivered',dict(route='ntfy',routes=['ntfy'],counts={EVENT:2}))
        self.assertEqual('closed',self.lookup(plan)['status'])


class Wiring(Recovery):
    def test_actions_are_reachable_through_operations_feed(self):
        self.assertEqual([],op.dispatch(self.db,'incident-report',{})['causes'])
        self.assertEqual('nothing',op.dispatch(self.db,'recovery-plan',dict(kind=rec.KIND,route='',role='local'))['status'])

    def test_active_claim_cannot_be_released_or_bypassed(self):
        self.defer()
        self.db.execute('UPDATE delivery SET due=?',(self.now+240,))
        self.db.commit()
        before=self.rows()
        self.assertEqual('blocked',self.plan()['status'])
        with self.assertRaises(ValueError):
            op.dispatch(self.db,'retry',{})
        self.assertEqual(before,self.rows())


if __name__=='__main__':
    unittest.main()
