import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import node_inventory as inventory
import service_snapshot


def entry(identifier, label, domain='system'):
    return dict(id=identifier, role='home' if identifier.startswith('S') else 'brain',
                title='점검 예시', stream='NODE', direction='보류', domain=domain,
                match=hashlib.sha256(label.encode()).hexdigest())


def registration(name='sample-task', domain='system', output='\tstate = running', triggers=''):
    row = service_snapshot.service(name, domain, output, triggers)
    source, account = ('daemon', 'specified') if domain == 'system' else ('userAgent', 'session')
    row.update(registrations=[dict(source=source, account=account, owner='b'*64, definition='c'*64)])
    return row


def snapshot(*rows, **fields):
    data = dict(nodeID='a'*64, observed='2026-01-01T00:00:00Z', coverage='private-coverage',
                rows=list(rows), unreadable={'system': 0, 'gui': 0})
    data.update(fields)
    return data


class NodeInventoryTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'catalog.json'
        catalog = patch.object(inventory, '_CATALOG', self.path)
        catalog.start()
        self.addCleanup(catalog.stop)
        clock = patch.object(inventory, 'time')
        self.now = clock.start().time
        self.now.return_value = 1767225601
        self.addCleanup(clock.stop)
        self.catalog(entry('S01', 'sample-task'), entry('I01', 'sample-task', 'gui'))

    def catalog(self, *entries):
        self.path.write_text(json.dumps(entries), encoding='utf-8')

    def test_absence_is_not_an_empty_probe_and_roles_do_not_mix(self):
        with patch.object(service_snapshot, 'snapshot', side_effect=AssertionError('unexpected probe')):
            result = inventory.inventory('home', None)
            self.assertFalse(result['fresh'])
            self.assertEqual((result['nodeID'], result['revision']), ('', ''))
            self.assertEqual([(row['id'], row['status']) for row in result['rows']], [('S01', '미관측')])
            row = inventory.inventory('brain', snapshot())['rows'][0]
            self.assertEqual((row['id'], row['status']), ('I01', '누락 후보'))
            self.assertIn('이전·폐기', row['detail'])
            self.assertEqual(inventory.catalog('local'), [])
        with self.assertRaises(ValueError):
            inventory.inventory('other', None)

    def test_exact_role_domain_and_identifier_without_opaque_evidence_leaks(self):
        row = registration(domain='gui')
        row['detail'] = 'private-detail'
        vm = dict(id='vm/Lima/sample-task', title='sample-task', status='실행 중', detail='', warning=False)
        data = snapshot(row, vm)
        result = inventory.inventory('brain', data)
        self.assertTrue(result['fresh'])
        matched, = result['rows']
        self.assertEqual(matched['status'], '실행 중')
        self.assertFalse(matched['warning'])
        self.assertIn('I01', matched['title'])
        for part in ('NODE', '보류', '사용자 에이전트', '현재 로그인 계정', '기능 응답·업무 성공 미확인'):
            self.assertIn(part, matched['detail'])
        for role in ('brain', 'home', 'local'):
            output = json.dumps(inventory.inventory(role, data))
            for private in ('sample-task', 'private-detail', 'private-coverage'):
                self.assertNotIn(private, output)
        held = inventory.inventory('home', data)['rows']
        self.assertEqual(len(held), 2)
        self.assertTrue(all(r['warning'] and '도메인' in r['detail'] for r in held))
        self.assertEqual(inventory.inventory('local', data)['rows'][0]['status'], '실행 중')

    def test_split_only_at_domain_and_never_match_by_title_alone(self):
        self.catalog(entry('S01', 'task/chunk'), entry('S02', 'chunk'))
        row = registration('task/chunk')
        result = {r['id']: r for r in inventory.inventory('home', snapshot(row))['rows']}
        self.assertEqual(result['S01']['status'], '실행 중')
        self.assertEqual(result['S02']['status'], '누락 후보')
        row['title'] = 'chunk'
        result = inventory.inventory('home', snapshot(row))
        self.assertIn('불일치', result['message'])
        self.assertEqual([r['status'] for r in result['rows']], ['대조 보류', '대조 보류'])

    def test_collisions_are_not_resolved_by_order_or_case(self):
        one, two = registration(), registration('Sample-Task')
        duplicated = registration()
        duplicated['registrations'] *= 2
        for rows in ((one, two), (two, one), (one, one), (duplicated,)):
            with self.subTest(count=len(rows)):
                result = inventory.inventory('home', snapshot(*rows))
                self.assertTrue(all(r['status'] == '중복' and r['warning'] for r in result['rows']))
        self.catalog(entry('S01', 'sample-task'), entry('S02', 'sample-task'))
        self.assertEqual([r['status'] for r in inventory.inventory('home', snapshot(one))['rows']], ['중복']*2)
        self.catalog(entry('S01', 'sample-task'), entry('S02', 'sample-task', 'gui'))
        result = inventory.inventory('home', snapshot(one, registration(domain='gui')))
        self.assertTrue(all(not r['warning'] for r in result['rows']))

    def test_current_process_and_previous_exit_are_distinct_from_health(self):
        for state, code, status, warning in [('running', 1, '실행 중', False),
                                             ('not running', 0, '예약·대기', False),
                                             ('not running', 1, '직전 오류', True)]:
            row = registration(output=f'\tstate = {state}\n\tlast exit code = {code}', triggers='StartInterval')
            item, = inventory.inventory('home', snapshot(row))['rows']
            self.assertEqual((item['status'], item['warning']), (status, warning))
            self.assertIn('기능 응답·업무 성공 미확인', item['detail'])
            self.assertIn('StartInterval', item['detail'])
            self.assertIn('미처리분' if code else '직전 종료 0', item['detail'])
        item, = inventory.inventory('home', snapshot(registration(output=None)))['rows']
        self.assertEqual((item['status'], item['warning']), ('미적재·확인 제한', True))
        self.catalog(entry('S14', 'sample-task'))
        item, = inventory.inventory('home', snapshot(registration()))['rows']
        self.assertIn('인계 금지', item['detail'])
        self.assertEqual((item['status'], item['warning']), ('실행 중', True))

    def test_missing_identity_or_source_does_not_upgrade_legacy_observations(self):
        for node in (None, 'private-node', 'A'*64):
            result = inventory.inventory('home', snapshot(registration(), nodeID=node))
            self.assertEqual((result['fresh'], result['nodeID'], result['revision']), (False, '', ''))
            self.assertEqual(result['rows'][0]['status'], '대조 보류')
            self.assertNotIn('private-node', json.dumps(result))
        for records in (None, [], [{'source': 'daemon'}], registration(domain='gui')['registrations']):
            row = dict(registration(), registrations=records)
            self.assertEqual(inventory.inventory('home', snapshot(row))['rows'][0]['status'], '대조 보류')
        self.catalog(entry('S01', 'sample-task', 'unknown'))
        rows = inventory.inventory('home', snapshot(registration()))['rows']
        self.assertTrue(all(r['status'] == '대조 보류' for r in rows))

    def test_partial_access_only_blocks_omissions_in_the_affected_domain(self):
        self.catalog(entry('S01', 'sample-task'), entry('S02', 'unseen'), entry('S03', 'unseen-gui', 'gui'))
        data = snapshot(registration(), registration('extra'), unreadable={'system': 1, 'gui': 0})
        result = inventory.inventory('home', data)
        self.assertIn('접근·판독 제한', result['message'])
        statuses = {r['id']: r['status'] for r in result['rows']}
        self.assertEqual([statuses[k] for k in ('S01', 'S02', 'S03')], ['실행 중', '대조 보류', '누락 후보'])
        self.assertIn('신규', statuses.values())
        self.assertNotIn('extra', json.dumps(result))

    def test_freshness_boundary_and_future_clock_do_not_change_revision(self):
        revisions = set()
        for age, fresh, note in ((-1, False, '미래'), (0, True, ''), (899, True, ''), (900, False, '오래된')):
            self.now.return_value = 1767225600 + age
            result = inventory.inventory('home', snapshot(registration()))
            self.assertEqual(result['fresh'], fresh)
            self.assertEqual(result['rows'][0]['warning'], not fresh)
            if note:
                self.assertIn(note, result['message'])
            revisions.add(result['revision'])
        self.assertEqual(len(revisions), 1)

    def test_revision_binds_identity_registration_and_owner_not_runtime(self):
        def revision(*rows, **kwargs):
            return inventory.inventory('home', snapshot(*rows, **kwargs))['revision']
        first, second = registration(), registration('second')
        base = revision(first, second)
        changed = registration(output='\tstate = not running\n\tlast exit code = 1\n\truns = 42')
        self.assertEqual(base, revision(second, changed, observed='2026-01-01T00:00:01Z'))
        self.assertNotEqual(base, revision(first, second, nodeID='f'*64))
        self.assertNotEqual(base, revision(registration(domain='gui'), second))
        self.assertNotEqual(base, revision(first, registration('replacement')))
        for field in ('owner', 'definition'):
            changed = registration()
            changed['registrations'][0][field] = 'f'*64
            self.assertNotEqual(base, revision(changed, second))

    def test_malformed_catalog_never_discloses_contents_or_picks_first_id(self):
        self.catalog(entry('S01', 'first'), entry('S01', 'second'))
        with self.assertRaises(ValueError):
            inventory.catalog('home')
        self.path.write_text('private-payload', encoding='utf-8')
        with self.assertRaises(ValueError) as caught:
            inventory.catalog('home')
        self.assertNotIn('private-payload', str(caught.exception))
