from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch
from uuid import UUID

import account_counts as counts


class AccountCountsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.library = Path(folder.name) / 'Library #1?'
        override = patch.object(counts, 'LIBRARY', self.library)
        override.start()
        self.addCleanup(override.stop)
        groups = self.library / 'Group Containers'
        self.calendar = groups / 'group.com.apple.calendar/Calendar.sqlitedb'
        self.contacts = self.library / 'Application Support/AddressBook/Sources'
        self.reminders = groups / 'group.com.apple.reminders/Container_v1/Stores'

    def create(self, path, sql):
        path.parent.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(path)) as db:
            db.executescript(sql)

    def test_calendar_child_links_and_empty_store(self):
        self.create(self.calendar, '''
            CREATE TABLE Store(external_id);
            INSERT INTO Store VALUES ('child'), ('empty'), ('unrelated');
            CREATE TABLE Calendar(store_id);
            INSERT INTO Calendar VALUES (1), (1), (3);
            CREATE TABLE CalendarItem(calendar_id, entity_type, hidden);
            INSERT INTO CalendarItem VALUES (1,2,0), (2,2,NULL), (1,2,1), (1,1,0), (3,2,0);
        ''')
        result = counts.account_counts({'a': {'root', 'child'}, 'b': {'empty'}, 'c': {'unknown'}})
        self.assertEqual(result['a']['calendar'], {'count': 2, 'reason': ''})
        self.assertEqual(result['b']['calendar']['count'], 0)
        self.assertIsNone(result['c']['calendar']['count'])
        self.assertEqual(result['c']['calendar']['reason'], counts.UNLINKED)

    def test_contacts_only_linked_source_and_contact_entity(self):
        sql = '''
            CREATE TABLE Z_PRIMARYKEY(Z_NAME, Z_ENT);
            INSERT INTO Z_PRIMARYKEY VALUES ('ABCDContact', 23), ('ABCDGroup', 24);
            CREATE TABLE ZABCDRECORD(Z_PK, Z_ENT);
            INSERT INTO ZABCDRECORD VALUES (1,23), (2,24);
        '''
        for directory in (self.contacts / 'linked', self.contacts.parent, self.contacts / 'other'):
            self.create(directory / 'AddressBook-v22.abcddb', sql)
        result = counts.account_counts({'a': {'linked'}, 'b': {'LINKED'}})
        self.assertEqual(result['a']['contacts']['count'], 1)
        self.assertIsNone(result['b']['contacts']['count'])
        duplicate = counts.account_counts({'a': {'linked'}, 'b': {'linked'}})
        for account in duplicate.values():
            self.assertEqual(account['contacts'], {'count': None, 'reason': counts.AMBIGUOUS})

    def test_binary_reminder_account_and_deleted_rows(self):
        key = UUID('abcdefff-0000-0000-0000-000000000001')
        sql = f'''
            CREATE TABLE Z_PRIMARYKEY(Z_NAME, Z_ENT);
            INSERT INTO Z_PRIMARYKEY VALUES ('REMCDAccount', 8);
            CREATE TABLE ZREMCDOBJECT(Z_PK, Z_ENT, ZIDENTIFIER, ZMARKEDFORDELETION);
            INSERT INTO ZREMCDOBJECT VALUES (1,8,X'{key.hex}',0), (2,8,'gone',1), (3,7,'other',0);
            CREATE TABLE ZREMCDREMINDER(Z_PK, ZACCOUNT, ZMARKEDFORDELETION);
            INSERT INTO ZREMCDREMINDER VALUES (1,1,1),(2,1,0),(3,2,0),(4,3,0);
        '''
        self.create(self.reminders / 'Data-first.sqlite', sql)
        keys = {'cloud': {str(key).upper(), str(key)}, 'b': {'gone', 'other'}}
        result = counts.account_counts(keys)
        self.assertEqual(result['cloud']['reminders']['count'], 1)
        self.assertIsNone(result['b']['reminders']['count'])
        self.create(self.reminders / 'Data-duplicate.sqlite', sql)
        result = counts.account_counts(keys)
        self.assertEqual(result['cloud']['reminders'], {'count': None, 'reason': counts.AMBIGUOUS})

    def test_missing_unsupported_and_access_denied_are_distinct(self):
        self.create(self.calendar, 'CREATE TABLE Unrelated(value);')
        keys = {'a': {'child'}}
        result = counts.account_counts(keys)['a']
        self.assertEqual(result['contacts'], {'count': None, 'reason': counts.MISSING})
        self.assertEqual(result['calendar'], {'count': None, 'reason': counts.SCHEMA})
        with patch.object(Path, 'iterdir', side_effect=PermissionError('private path')):
            result = counts.account_counts(keys)['a']
        self.assertEqual(result['reminders'], {'count': None, 'reason': counts.DENIED})
        self.assertFalse(self.reminders.exists())


if __name__ == '__main__':
    unittest.main()
