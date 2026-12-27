import datetime
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import patch

import node_control as control
import node_ledger as ledger
import operations_feed as feed
import service_snapshot as sensor
import signing


class ControlTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.stamp = 1800000000
        self.ticks = 3600
        self.machine = 'a'*64
        self.session = 'AB327588-BABE-4E86-BB9E-743B66FA512B'
        self.probe = dict(nodeID=self.machine,rows=[],coverage='isolated',unreadable={'gui':0,'system':0},
                          observed=datetime.datetime.fromtimestamp(self.stamp,datetime.timezone.utc).isoformat())
        clean = patch.dict(os.environ, {k:v for k,v in os.environ.items() if not k.startswith('SSH_')}, clear=True)
        clean.start()
        self.addCleanup(clean.stop)
        for p in (patch.object(feed,'ROOT',self.root/'observations'),
                  patch.object(sensor,'identity',side_effect=lambda:self.machine),
                  patch.object(sensor,'boot_session',side_effect=lambda:self.session),
                  patch.object(sensor,'snapshot',return_value=self.probe),
                  patch.object(ledger,'now',side_effect=lambda:self.stamp),
                  patch.object(control.node_inventory.time,'time',side_effect=lambda:self.stamp),
                  patch.object(ledger,'ticks',side_effect=lambda:self.ticks)):
            p.start()
            self.addCleanup(p.stop)
        self.db = feed.database()
        self.addCleanup(self.db.close)
        ledger.schema(self.db)
        self.args = dict(role='brain',origin='local',confirmed=True)
        self.record = dict(observed=self.stamp,freeBytes=50000000000,load=0.25,uptime=1000,pressure='normal',status='ok')

    def request(self,action,**fields):
        return control.dispatch(self.db,action,dict(self.args,**fields))

    def authorize(self):
        state = self.request('probe')
        self.request('allow',nodeID=state['nodeID'],revision=state['revision'],generation=state['authority']['generation'])
        return self.request('plan',serviceID='health')

    def test_real_catalog_no_auto_connection_and_distinct_roles(self):
        with patch.object(feed,'read_snapshot',side_effect=AssertionError('network')):
            for role, prefix, count in [('home','S',64),('brain','I',14)]:
                state = self.request('show',role=role,origin='remote')
                self.assertEqual([r['id'] for r in state['rows']],[f'{prefix}{i:02d}' for i in range(1,count+1)])
                self.assertTrue(all(r['warning'] and r['status']=='미관측' for r in state['rows']))
                self.assertNotIn('authority',state)
                for action in ('allow','apply','revoke','receipt','plan'):
                    with self.assertRaisesRegex(ValueError,'원격'):
                        self.request(action,role=role,origin='remote')
                with self.assertRaises(ValueError):
                    self.request('probe',role=role,origin='remote',confirmed=False)

    def test_pinned_probe_denied_is_not_zero_or_fresh_and_unknown_pilot_is_rejected(self):
        plan = self.authorize()
        with patch.object(feed,'read_snapshot',side_effect=PermissionError()):
            with self.assertRaisesRegex(ValueError,'조사 실패'):
                self.request('probe')
        failed = self.request('show')
        self.assertIn('최근 조사 실패',failed['message'])
        self.assertFalse(failed['fresh'])
        self.assertFalse(failed['authority']['enabled'])
        self.assertEqual(failed['observed'],plan['observed'])
        with self.assertRaises(ValueError): self.request('apply',plan=plan)
        with self.assertRaises(ValueError): self.request('gate-show',serviceID='S48')

    def test_grant_cannot_cross_roles_service_scopes_or_revisions(self):
        plan = self.authorize()
        for fields in (dict(role='home'),dict(serviceID='I13'),dict(serviceID='arbitrary')):
            with self.assertRaises(ValueError): self.request('plan',**fields)
        with self.assertRaises(ValueError): self.request('allow',nodeID=plan['nodeID'],revision='bad',generation=1)
        with patch.object(ledger,'sample') as sample:
            self.probe['unreadable']['gui'] = 1
            result = self.request('apply',plan=plan)
            self.assertEqual(result['state'],'aborted')
            sample.assert_not_called()

    def test_runner_update_and_remote_session_cannot_apply_local_approval(self):
        plan = self.authorize()
        with patch.object(ledger,'_execution_revision',return_value='b'*64),self.assertRaises(ValueError):
            self.request('apply',plan=plan)
        with patch.dict(os.environ,SSH_TTY='/dev/ttys000'),self.assertRaisesRegex(ValueError,'세션'):
            self.request('apply',plan=plan)
        self.assertEqual(self.request('show')['receipts'],[])

    def test_100_replays_and_collision_only_publish_once(self):
        plan = self.authorize()
        with patch.object(ledger,'sample',return_value=self.record) as sample:
            original = self.request('apply',plan=plan)
            self.assertEqual(original['report'],self.record)
            for _ in range(99):
                self.assertEqual(self.request('apply',plan=plan),original)
            for change in (dict(generation=9),dict(action='restart'),dict(owner=-1),dict(protocolVersion=0),dict(extra='secret')):
                with self.assertRaisesRegex(ValueError,'다른 내용'):
                    self.request('apply',plan=dict(plan,**change))
            self.assertEqual(sample.call_count,1)
            self.assertEqual(self.db.execute("SELECT count(*) FROM node_audit WHERE event='conflict'").fetchone()[0],5)
            self.assertNotIn('secret',''.join(self.db.iterdump()))
            self.request('revoke')
            self.assertEqual(self.request('apply',plan=plan),original)

    def test_approval_boundaries_and_replacement(self):
        plan = self.authorize()
        with patch.object(ledger,'sample',return_value=self.record) as sample:
            for elapsed in (-1,300,3600):
                self.stamp, self.ticks = plan['issuedAt']+elapsed, plan['ticks']+elapsed
                with self.assertRaises(ValueError): self.request('apply',plan=plan)
            self.stamp,self.ticks = plan['issuedAt']+299,plan['ticks']+299
            for key,value in [('session','313AB3DA-DB2A-4943-87F8-7D9EBA9F67F7'),('machine','b'*64),('ticks',plan['ticks']+1)]:
                with patch.object(self,key,value),self.assertRaises(ValueError): self.request('apply',plan=plan)
            with self.assertRaises(ValueError): self.request('apply',plan=plan,confirmed=False)
            sample.assert_not_called()
            self.assertEqual(self.request('apply',plan=plan)['state'],'completed')
            sample.assert_called_once()

    def test_old_generation_blocked_even_when_regranted(self):
        old = self.authorize()
        self.request('revoke')
        fresh = self.request('show')
        self.request('allow',nodeID=fresh['nodeID'],revision=fresh['revision'],generation=fresh['authority']['generation'])
        with self.assertRaises(ValueError): self.request('apply',plan=old)
        self.assertGreater(self.request('plan',serviceID='health')['generation'],old['generation'])

    def test_crash_recovery_and_update_guard_do_not_repeat_a_measurement(self):
        first = self.authorize()
        for phase in ('accepted','running','checking'):
            plan = first if phase=='accepted' else self.request('plan',serviceID='health')
            real_state = ledger._state
            def transition(db, op, state, report=None):
                if state == {'accepted':'running','running':'checking','checking':'completed'}[phase]:
                    raise SystemExit(9)
                real_state(db,op,state,report)
            with patch.object(ledger,'_state',side_effect=transition), patch.object(ledger,'sample',return_value=self.record):
                with self.assertRaises(SystemExit): self.request('apply',plan=plan)
            with self.assertRaisesRegex(ValueError,'미종결'), signing.node_access(self.root,replacing=True):
                self.fail('update started')
            with self.assertRaisesRegex(ValueError,'이전 점검'): self.request('plan',serviceID='health')
            with patch.object(ledger,'sample',side_effect=AssertionError('replayed')):
                self.assertEqual(self.request('apply',plan=plan)['state'],phase)
                with patch.object(self,'machine','b'*64):
                    self.assertEqual(self.request('receipt',operationID=plan['operationID'])['state'],'unknown')
                result = self.request('receipt',operationID=plan['operationID'])
                self.assertEqual((result['state'],result['report']),('aborted',None))
                self.assertEqual(self.request('apply',plan=plan),result)
        with signing.node_access(self.root,replacing=True):
            with self.assertRaisesRegex(ValueError,'교체 중'), signing.node_access(self.root):
                self.fail('concurrent operation')
        self.db.execute('UPDATE node_version SET version=99')
        self.db.commit()
        with self.assertRaisesRegex(ValueError,'판본'),signing.node_access(self.root,replacing=True):
            self.fail('upgrade from newer ledger')
        with self.assertRaises(ValueError): ledger.schema(self.db)

    def test_parallel_requests_and_midflight_revocation(self):
        plan = self.authorize()
        other = self.request('plan',serviceID='health')
        started,release = threading.Event(),threading.Event()
        results = []
        def measure():
            started.set()
            if not release.wait(5): raise RuntimeError('release')
            return self.record
        def run():
            db = sqlite3.connect(feed.ROOT/'history.sqlite')
            try: results.append(control.dispatch(db,'apply',dict(self.args,plan=plan)))
            finally: db.close()
        with patch.object(ledger,'sample',side_effect=measure) as sample:
            worker = threading.Thread(target=run)
            worker.start()
            try:
                self.assertTrue(started.wait(5))
                self.assertEqual(self.request('apply',plan=plan)['state'],'running')
                self.assertTrue(self.request('receipt',operationID=plan['operationID'])['pending'])
                self.assertEqual(self.request('show',role='home')['pendingRole'],'brain')
                with self.assertRaises(ValueError): self.request('apply',plan=other)
                self.request('revoke')
            finally:
                release.set()
                worker.join(5)
            self.assertEqual(len(results),1)
            self.assertEqual((results[0]['state'],results[0]['report']),('revoked',None))
            sample.assert_called_once()

    def test_verified_pilot_is_consumed_once_and_its_receipt_fences_rollback(self):
        entry = dict(role='brain',id='I13',title='점검',domain='system',direction='인계',stream='NODE',
                     match=hashlib.sha256(b'sample').hexdigest())
        reg = dict(owner='b'*64,source='daemon',account='specified',definition='c'*64)
        self.probe['rows'] = [dict(id='system/sample',title='sample',status='예약·대기',warning=False,
                                   registrations=[reg],detail='',conditions=['StartInterval'],lastResult='zero')]
        day = 86400
        def advance(days):
            self.stamp += days*day
            self.ticks += days*day
            self.probe['observed'] = datetime.datetime.fromtimestamp(self.stamp,datetime.timezone.utc).isoformat()
            self.request('probe')
        def submit(stage,**fields):
            state = self.request('gate-show',serviceID='I13')
            return self.request('gate-'+stage,serviceID='I13',seq=state['seq'],nodeID=state['nodeID'],
                                revision=state['revision'],evidence=dict(proof='P-1',nextReview=self.stamp+30*day,**fields))
        with patch.object(control.node_inventory,'catalog',return_value=[entry]),patch.object(ledger,'sample',return_value=self.record) as sample:
            advance(0)
            view = self.request('gate-show',serviceID='I13')
            self.request('gate-start',serviceID='I13',seq=view['seq'],nodeID=view['nodeID'],revision=view['revision'],
                         evidence=dict(owner='A-1',targetOwner='A-2',approver='A-3',source='S-1',dependencies='D-1',
                                       direction='인계',reason='R-1',rpo=15,rto=60,nextReview=self.stamp+30*day,resolved=True))
            advance(7)
            submit('g0',lastSuccess=self.stamp-30,missing=0,unknown=0,approver='A-3',catalog=True,observation=True)
            with self.db:
                self.db.execute('INSERT INTO node_restores VALUES(?,?,0)',('e'*64,self.stamp))
            submit('g1',backupID='e'*64,loss=10,recovery=45,reviewer='R-2',scope=True,function=True,readonly=True)
            advance(3)
            submit('g2',cycles=2,differences=0,effects=0,reviewer='R-2',matched=True)
            state = self.request('show')
            self.request('allow',nodeID=state['nodeID'],revision=state['revision'],generation=0)
            with self.assertRaises(ValueError): self.request('plan',serviceID='I13')
            submit('g3',drain='D-2',unknown=0,fence='F-1',finalCopy='C-3',approver='A-3',exclusive=True,scope=True)
            approved = self.request('plan',serviceID='I13')
            second = self.request('plan',serviceID='I13')
            receipt = self.request('apply',plan=approved)
            self.assertEqual(receipt['state'],'completed')
            with self.assertRaises(ValueError): self.request('apply',plan=second)
            self.assertEqual(self.request('apply',plan=approved),receipt)
            sample.assert_called_once()
            self.request('gate-stop',serviceID='I13')
            view = self.request('gate-show',serviceID='I13')
            actions = [f['id'] for f in view['forms']]
            self.assertIn('after',actions)
            self.assertNotIn('before',actions)

    def test_restore_proof_is_only_accepted_from_a_verified_restore(self):
        proof = dict(verified=True,verifiedAt=self.stamp,backupID='f'*64,rehearsal=True)
        count = lambda: self.db.execute('SELECT rehearsal FROM node_restores').fetchall()
        with patch.object(control.node_restore,'dispatch',return_value=proof):
            self.request('dr-compare',kind='restore')
            self.request('dr-apply',kind='backup')
            self.assertEqual(count(),[])
            self.request('dr-apply',kind='restore',rehearsal=False)
            self.assertEqual(count(),[(1,)])
            proof['rehearsal'] = False
            self.request('dr-apply',kind='restore')
            self.assertEqual(count(),[(0,)])

    def test_operator_can_confirm_backup_from_a_separate_cli_process(self):
        export, copies = self.root/'export',self.root/'copies'
        export.mkdir()
        copies.mkdir()
        (export/'sample').write_bytes(b'isolated data')
        def invoke(action, **extras):
            request = dict(kind='backup',source=str(export),destination=str(copies),rehearsal=True,**extras)
            result = subprocess.run([Path(control.__file__).parent/'maru','node',action],
                                    env=dict(os.environ,HOME=str(self.root/'isolated')),
                                    input=json.dumps(request),text=True,capture_output=True,timeout=10)
            self.assertEqual(result.returncode,0,result.stderr)
            return json.loads(result.stdout)
        plan = invoke('dr-plan')
        saved = invoke('dr-apply',token=plan['token'],confirmed=True)
        self.assertTrue(saved['verified'] and saved['rehearsal'])
        self.assertEqual((Path(saved['path'])/'data'/'sample').read_bytes(),b'isolated data')

    def test_cli_reads_catalog_in_isolated_home(self):
        maru = Path(control.__file__).parent/'maru'
        result = subprocess.run([maru,'node','show'],env=dict(os.environ,HOME=str(self.root/'clean')),
                                input=json.dumps(self.args),text=True,capture_output=True,timeout=10)
        self.assertEqual(result.returncode,0,result.stderr)
        status = json.loads(result.stdout)
        self.assertEqual((status['fresh'],status['pilot'],len(status['rows'])),(False,'I13',14))
        self.assertEqual(status['authority']['generation'],0)
