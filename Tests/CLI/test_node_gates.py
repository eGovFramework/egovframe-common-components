import json
import sqlite3
import unittest
from unittest.mock import patch

import node_gates as gates


DAY = 86400
BACKUP = 'a' * 64
NEXT_BACKUP = 'b' * 64


class GateTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.execute('CREATE TABLE node_restores(backupID TEXT PRIMARY KEY, verifiedAt INTEGER, rehearsal INTEGER)')
        self.now = 1800000000
        clock = patch.object(gates, '_now', side_effect=lambda: self.now)
        clock.start()
        self.addCleanup(clock.stop)
        self.target = dict(role='brain', serviceID='I13', origin='local')
        self.row = dict(id='I13', binding='c' * 64, warning=False, status='예약·대기')
        self.inv = dict(fresh=True, nodeID='d' * 64, revision='e' * 64, rows=[self.row], message='관측')
        self.deadline = self.now + 40 * DAY
        self.evidence = dict(
            note=dict(owner='OP-1', issue='결과 불명', impact='ERR-1', lastSuccess='unknown', missing='unknown',
                      dependencies='DEP-1', proof='E-1', nextReview=self.deadline),
            start=dict(owner='OP-1', targetOwner='OP-2', approver='A-1', source='SRC-1', dependencies='DEP-1',
                       direction='인계', reason='R-1', rpo=60, rto=240, nextReview=self.deadline, resolved=True),
            g0=dict(lastSuccess=self.now, missing=0, unknown=0, proof='E-2', approver='A-1',
                    nextReview=self.deadline, catalog=True, observation=True),
            g1=dict(backupID=BACKUP, loss=60, recovery=240, proof='E-3', reviewer='OP-3', nextReview=self.deadline,
                    scope=True, function=True, readonly=True),
            g2=dict(cycles=2, differences=0, effects=0, proof='E-4', reviewer='OP-3', nextReview=self.deadline, matched=True),
            replay=dict(proof='E-5', reviewer='OP-3', isolated=True),
            g3=dict(drain='D-1', unknown=0, fence='F-1', finalCopy='C-1', proof='E-6', approver='A-1',
                    nextReview=self.deadline, exclusive=True, scope=True),
            g4=dict(cycles=2, differences=0, backupID=NEXT_BACKUP, proof='E-7', reviewer='OP-3', approver='A-1',
                    nextReview=self.deadline, receipt=True, restore=True, handoff=True),
            review=dict(proof='E-8', reviewer='OP-3', nextReview=self.deadline, current=True),
            before=dict(proof='E-9', approver='A-1', blocked=True),
            after=dict(preserved='P-1', reverse='D-2', unknown=0, proof='E-10', reviewer='OP-3', approver='A-1', blocked=True),
        )

    def show(self):
        return gates.dispatch(self.db, 'gate-show', self.target, self.inv)

    def submit(self, action, *, view=None, **overrides):
        view = view or self.show()
        request = dict(self.target, seq=view['seq'], nodeID=view['nodeID'], revision=view['revision'],
                       evidence=dict(self.evidence.get(action, {}), **overrides))
        return gates.dispatch(self.db, 'gate-' + action, request, self.inv)

    def blocked(self, action, **changes):
        before = self.show()
        with self.assertRaises(ValueError):
            self.submit(action, **changes)
        self.assertEqual(self.show()['history'], before['history'])

    def restore(self, identity=BACKUP, rehearsal=False):
        with self.db:
            self.db.execute('INSERT INTO node_restores VALUES(?,?,?)', (identity, self.now, int(rehearsal)))

    def g0(self):
        self.submit('start')
        self.now += 7 * DAY
        self.submit('g0')

    def g1(self):
        self.g0()
        self.restore()
        self.submit('g1')

    def g2(self):
        self.g1()
        self.now += 3 * DAY
        self.submit('g2')

    def ready(self):
        return gates.pilot_ready(self.db, self.target['role'], self.target['serviceID'], self.inv['nodeID'], self.inv['revision'])

    def accept(self):
        with self.db:
            self.db.execute('BEGIN IMMEDIATE')
            gates.record_pilot(self.db, 'brain', 'I13', 'operation-1')

    def finish(self, success):
        with self.db:
            self.db.execute('BEGIN IMMEDIATE')
            gates.finish_pilot(self.db, 'brain', 'I13', 'operation-1', success)

    def test_warning_and_failed_observation_can_record_unknown_never_zero_or_advance(self):
        self.row['warning'] = True
        self.blocked('start')
        self.inv['fresh'] = False
        record = self.submit('note')
        self.assertIn('누락·미처리 건수: 미확인', record['history'][0]['detail'])
        self.row['warning'] = False
        self.blocked('start', resolution='X-1')
        self.inv['fresh'] = True
        self.blocked('start')
        self.submit('start', resolution='X-1')
        self.now += 7 * DAY - 1
        self.blocked('g0')
        self.now += 1
        for changes in [dict(missing=1), dict(unknown=1), dict(unknown=False), dict(lastSuccess=self.now + 1),
                        dict(observation=1), dict(catalog=False)]:
            self.blocked('g0', **changes)
        self.submit('g0')

    def test_stale_view_secret_and_replaced_registration(self):
        first = self.show()
        for value in ('/private/raw', 'AB-1\nraw', 'secret', 'A-1 '):
            with self.assertRaises(ValueError) as error:
                self.submit('start', owner=value)
            self.assertNotIn(value, str(error.exception))
        self.blocked('start', raw='not permitted')
        self.submit('start')
        self.now += 7 * DAY
        self.blocked('g0', view=first)
        view = self.show()
        self.inv.update(observed='later', revision='f' * 64)
        self.blocked('g0', view=view, drift='D-1')
        self.blocked('g0')
        self.inv['nodeID'] = 'a' * 64
        self.blocked('g0', drift='D-1')
        self.inv['nodeID'] = first['nodeID']
        self.row['binding'] = 'b' * 64
        self.blocked('g0', drift='D-1')
        self.row['binding'] = 'c' * 64
        record = self.submit('g0', drift='D-1')
        self.assertIn('D-1', record['history'][0]['detail'])
        self.assertNotIn('/private/raw', json.dumps(record))

    def test_restore_integrity_alone_is_not_an_independent_service_review(self):
        self.g0()
        self.restore(NEXT_BACKUP, rehearsal=True)
        self.assertFalse(self.show()['restores'])
        self.blocked('g1', backupID=NEXT_BACKUP)
        self.restore()
        for changes in [dict(backupID=NEXT_BACKUP), dict(reviewer='OP-1'), dict(reviewer='OP-2'),
                        dict(loss=61), dict(recovery=241), dict(loss=None), dict(function=False)]:
            self.blocked('g1', **changes)
        self.submit('g1')
        self.now += 3 * DAY - 1
        self.submit('replay')
        self.blocked('g2')
        self.now += 1
        self.blocked('g2', cycles=1)
        self.blocked('g2', effects=1)
        self.blocked('g2', differences=1)
        self.submit('g2')

    def test_remote_and_other_services_never_issue_pilot(self):
        self.target['origin'] = 'remote'
        self.g2()
        self.blocked('g3')
        self.assertFalse(self.ready())
        self.target.update(origin='local', serviceID='I12')
        self.row['id'] = 'I12'
        self.submit('start')
        self.now += 7 * DAY
        self.submit('g0')
        self.submit('g1')
        self.now += 3 * DAY
        self.submit('g2')
        self.blocked('g3')
        self.assertFalse(self.ready())

    def test_g3_expires_and_requires_new_approval_for_current_revision(self):
        self.target.update(role='home', serviceID='S48')
        self.row['id'] = 'S48'
        self.g2()
        self.blocked('g3', unknown=1)
        self.blocked('g3', exclusive=False)
        self.blocked('g3', scope=False)
        self.submit('g3')
        old = gates.pilot_approval(self.db, 'home', 'S48')
        self.assertTrue(self.ready())
        self.now += 300
        self.assertFalse(self.ready())
        self.submit('g3')
        self.assertNotEqual(old, gates.pilot_approval(self.db, 'home', 'S48'))
        self.inv['revision'] = 'b' * 64
        self.assertFalse(self.ready())
        self.blocked('g3')
        self.submit('g3', drift='D-1', nextReview=self.now + 1)
        self.assertTrue(self.ready())
        self.now += 1
        self.assertFalse(self.ready())
        self.submit('review')
        self.assertFalse(self.ready())
        self.submit('g3')
        self.assertTrue(self.ready())

    def test_ledger_rollback_is_atomic_and_unknown_survives_stop(self):
        self.g2()
        self.submit('g3')
        self.db.execute('BEGIN IMMEDIATE')
        self.assertTrue(self.ready())
        gates.record_pilot(self.db, 'brain', 'I13', 'operation-1')
        gates.finish_pilot(self.db, 'brain', 'I13', 'operation-1', True)
        self.db.rollback()
        self.assertTrue(self.ready())
        self.accept()
        self.assertTrue(gates.pilot_active(self.db, 'brain', 'I13', 'operation-1'))
        self.assertFalse(self.ready())
        with self.assertRaises(ValueError):
            self.accept()
        self.inv['fresh'] = False
        gates.dispatch(self.db, 'gate-stop', self.target, lambda: self.fail('stop must not read inventory'))
        self.assertFalse(gates.pilot_active(self.db, 'brain', 'I13', 'operation-1'))
        self.inv['fresh'] = True
        self.submit('note')
        for action in ('before', 'after', 'start', 'g3', 'g4'):
            self.blocked(action)
        with self.assertRaises(ValueError):
            gates.finish_pilot(self.db, 'brain', 'I13', 'wrong', False)
        with self.assertRaises(ValueError):
            self.finish(True)
        self.finish(False)
        self.blocked('before', resolution='R-1')
        self.blocked('after', unknown=1)
        self.blocked('after', blocked=False)
        self.submit('after')
        self.blocked('start')
        self.assertFalse(self.ready())

    def test_approval_expires_between_acceptance_and_publication(self):
        self.g2()
        self.submit('g3')
        self.accept()
        self.now += 300
        self.assertFalse(gates.pilot_active(self.db, 'brain', 'I13', 'operation-1'))
        with self.assertRaises(ValueError):
            self.finish(True)
        self.finish(False)
        self.blocked('before')
        self.blocked('g3')

    def test_pre_write_return_requires_isolation_then_new_observation(self):
        self.g2()
        self.submit('g3')
        self.submit('stop')
        self.assertFalse(self.ready())
        self.blocked('before', blocked=False)
        self.inv['fresh'] = False
        self.blocked('before')
        self.inv['fresh'] = True
        self.submit('before')
        self.blocked('g3')
        self.submit('start')
        self.blocked('g0')

    def test_handoff_needs_seven_days_and_another_independent_restore(self):
        self.g2()
        self.submit('g3')
        self.restore('f' * 64)
        self.accept()
        self.finish(True)
        self.now += 7 * DAY
        self.assertFalse(self.show()['restores'])
        self.blocked('g4', backupID=BACKUP)
        self.now -= 1
        self.restore(NEXT_BACKUP)
        self.blocked('g4')
        self.now += 1
        self.blocked('g4', backupID=BACKUP)
        self.blocked('g4', cycles=1)
        self.blocked('g4', receipt=False)
        self.blocked('g4', handoff=False)
        self.submit('g4')
        self.assertFalse(self.ready())
        self.blocked('g3')
        self.submit('stop')
        self.blocked('before')
        self.submit('after')
