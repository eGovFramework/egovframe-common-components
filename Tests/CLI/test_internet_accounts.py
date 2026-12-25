import json
import plistlib
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import internet_accounts as accounts


def create(path, sql):
    path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(path)) as db:
        db.executescript(sql)


class InternetAccountsTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.library = Path(folder.name)
        self.index = self.library / 'Accounts/Accounts4.sqlite'
        self.mail = self.library / 'Mail/V10/MailData/Envelope Index'
        self.notes = self.library / 'Group Containers/group.com.apple.notes/NoteStore.sqlite'
        create(self.index, '''
            CREATE TABLE ZACCOUNTTYPE(Z_PK, ZIDENTIFIER, ZOBSOLETE);
            INSERT INTO ZACCOUNTTYPE VALUES (1,'com.apple.account.Google',0),
                (2,'com.apple.account.IMAP',0),(3,'com.apple.account.AppleIDAuthentication',0);
            CREATE TABLE ZACCOUNT(Z_PK, ZIDENTIFIER, ZPARENTACCOUNT, ZACCOUNTTYPE, ZVISIBLE, ZACTIVE, ZUSERNAME);
            INSERT INTO ZACCOUNT VALUES (1,'root-key',NULL,1,1,1,'private@example.invalid'),
                (2,'mail-key',1,2,1,1,NULL),(3,'other-key',NULL,1,1,0,'private-other'),
                (4,'system-key',NULL,3,1,1,NULL),(5,'hidden-key',NULL,1,0,1,NULL);
            CREATE TABLE ZDATACLASS(Z_PK, ZNAME);
            INSERT INTO ZDATACLASS VALUES(1,'com.apple.Dataclass.Mail');
            CREATE TABLE Z_3ENABLEDDATACLASSES(Z_3ENABLEDACCOUNTS, Z_8ENABLEDDATACLASSES);
            INSERT INTO Z_3ENABLEDDATACLASSES VALUES(2,1),(3,1),(3,2);
            CREATE TABLE Z_3PROVISIONEDDATACLASSES(Z_3PROVISIONEDACCOUNTS, Z_8PROVISIONEDDATACLASSES);
            INSERT INTO Z_3PROVISIONEDDATACLASSES VALUES(1,2);
        ''')
        with closing(sqlite3.connect(self.index)) as db:
            db.execute('INSERT INTO ZDATACLASS VALUES(2,?)',
                       (plistlib.dumps({'$objects': ['$null', 'com.apple.Dataclass.Notes']},
                                       fmt=plistlib.FMT_BINARY),))
            db.commit()

    def result(self):
        data = accounts.snapshot(self.library)
        self.assertEqual(len(data['accounts']), 2)
        for private in ('private', 'example.invalid', '-key'):
            self.assertNotIn(private, json.dumps(data))
        return [{s['id']: s for s in a['services']} for a in data['accounts']]

    def test_parent_child_preferences_and_absent_stores(self):
        first, second = self.result()
        self.assertIs(first['mail']['active'], True)
        self.assertIs(first['notes']['active'], False)
        self.assertIs(second['mail']['active'], False)
        self.assertIsNone(first['mail']['count'])
        self.assertIsNone(second['notes']['count'])
        self.assertFalse(self.notes.exists())
        create(self.index, 'INSERT INTO Z_3PROVISIONEDDATACLASSES VALUES(1,1);')
        self.assertIs(self.result()[0]['mail']['active'], False)

    def test_mail_exact_owner_empty_and_deleted(self):
        create(self.mail, '''
            CREATE TABLE mailboxes(url);
            INSERT INTO mailboxes VALUES('imap://MAIL-key/inbox'),('imap://mail-key/archive'),
                ('imap://unrelated/mail-key'),('imap://mail-key-2/inbox'),('imap://other-key/inbox');
            CREATE TABLE messages(mailbox, deleted);
            INSERT INTO messages VALUES(1,0),(1,1),(2,0),(3,0),(4,0),(5,1);
        ''')
        first, second = self.result()
        self.assertEqual(first['mail']['count'], 2)
        self.assertEqual(second['mail']['count'], 0)
        create(self.index, "UPDATE ZACCOUNT SET ZIDENTIFIER='MAIL-KEY' WHERE Z_PK=3;")
        for account in self.result():
            self.assertIsNone(account['mail']['count'])

    def test_notes_zero_only_for_linked_account(self):
        create(self.notes, '''
            CREATE TABLE Z_PRIMARYKEY(Z_ENT,Z_NAME);
            INSERT INTO Z_PRIMARYKEY VALUES(1,'ICAccount'),(2,'ICNote');
            CREATE TABLE ZICCLOUDSYNCINGOBJECT(Z_PK,Z_ENT,ZIDENTIFIER,ZACCOUNT6,ZFOLDER,ZMARKEDFORDELETION);
            INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (1,1,'root-key',NULL,NULL,0),
                (2,1,'unrelated',NULL,NULL,0),(3,2,NULL,1,5,1),(4,2,NULL,2,6,0),(5,3,NULL,1,NULL,0);
        ''')
        first, second = self.result()
        self.assertEqual(first['notes']['count'], 0)
        self.assertIsNone(second['notes']['count'])
        create(self.notes, 'UPDATE ZICCLOUDSYNCINGOBJECT SET ZMARKEDFORDELETION=0 WHERE Z_PK=3;')
        self.assertEqual(self.result()[0]['notes']['count'], 1)
        create(self.notes, "DELETE FROM Z_PRIMARYKEY WHERE Z_NAME='ICNote';")
        self.assertIsNone(self.result()[0]['notes']['count'])

    def test_newest_index_and_unrecognized_service_provider(self):
        newest = self.index.with_name('Accounts10.sqlite')
        self.index.rename(newest)
        create(self.index, 'CREATE TABLE obsolete(value);')
        create(newest, '''
            UPDATE ZACCOUNTTYPE SET ZIDENTIFIER='private-vendor' WHERE Z_PK=1;
            INSERT INTO Z_3ENABLEDDATACLASSES VALUES(1,1);
        ''')
        first, second = self.result()
        self.assertTrue(first['mail']['active'])
        self.assertFalse(second['mail']['active'])

    def test_missing_enabled_relationship_preserves_account_and_unknown_state(self):
        create(self.index, 'DROP TABLE Z_3ENABLEDDATACLASSES;')
        data = accounts.snapshot(self.library)
        self.assertTrue(data['issue'])
        self.assertIsNone(self.result()[0]['notes']['active'])

    def test_valid_empty_index_ignores_historical_mail(self):
        create(self.mail, '''
            CREATE TABLE mailboxes(url);
            INSERT INTO mailboxes VALUES('imap://aaaaaaaa-1111-2222-3333-444444444444/inbox');
            CREATE TABLE messages(mailbox, deleted);
        ''')
        create(self.index, 'DELETE FROM ZACCOUNT WHERE ZACCOUNTTYPE IN (1,2);')
        # A system-only identity is not a user account.
        self.assertEqual(accounts.snapshot(self.library), {'accounts': [], 'notice': ''})
        create(self.index, 'DELETE FROM ZACCOUNT;')
        self.assertEqual(accounts.snapshot(self.library), {'accounts': [], 'notice': ''})

    def test_generic_open_failure_does_not_request_disk_access(self):
        with patch.object(sqlite3, 'connect', side_effect=sqlite3.OperationalError('unable to open database file')):
            data = accounts.snapshot(self.library)
        self.assertEqual(data['accounts'], [])
        self.assertIn('다시 조회', data['issue'])
        self.assertNotIn('전체 디스크 접근', data['issue'])
        self.assertFalse(data.get('requiresFullDiskAccess'))

    def test_denied_mail_counts_preserve_account_settings(self):
        with patch.object(accounts, '_mail_path', side_effect=PermissionError('private-path')):
            data = accounts.snapshot(self.library)
        self.assertTrue(data['requiresFullDiskAccess'])
        self.assertTrue(data['accounts'][0]['services'][0]['active'])
        self.assertIsNone(data['accounts'][0]['services'][0]['count'])
        self.assertNotIn('private-path', json.dumps(data))

    def test_denied_index_reports_recovery_without_raw_error(self):
        with patch.object(accounts, '_open', side_effect=PermissionError('private-path')):
            data = accounts.snapshot(self.library)
        self.assertEqual(data['accounts'], [])
        self.assertIn('전체 디스크 접근 권한', data['issue'])
        self.assertTrue(data['requiresFullDiskAccess'])
        self.assertNotIn('private-path', json.dumps(data))

    def test_unsupported_latest_index_never_reuses_stale_accounts(self):
        create(self.index.with_name('Accounts5.sqlite'), 'CREATE TABLE unknown(value);')
        data = accounts.snapshot(self.library)
        self.assertEqual(data['accounts'], [])
        self.assertIn('형식', data['issue'])
        self.assertFalse(data.get('requiresFullDiskAccess'))

    def test_mail_only_fallback_groups_remote_uuid_without_exposing_identity(self):
        self.index.unlink()
        create(self.mail, '''
            CREATE TABLE mailboxes(url);
            INSERT INTO mailboxes VALUES('imap://AAAAAAAA-1111-2222-3333-444444444444/private'),
                ('imap://aaaaaaaa-1111-2222-3333-444444444444/archive'),
                ('ews://bbbbbbbb-1111-2222-3333-444444444444/empty'),
                ('local://cccccccc-1111-2222-3333-444444444444/inbox'),
                ('imap://private@example.invalid/inbox');
            CREATE TABLE messages(mailbox, deleted);
            INSERT INTO messages VALUES(1,0),(1,1),(2,0),(4,0),(5,0);
        ''')
        data = accounts.snapshot(self.library)
        self.assertTrue(data['issue'])
        self.assertIn('Mail', data['notice'])
        services = [a['services'][0] for a in data['accounts']]
        self.assertEqual([s['count'] for s in services], [2, 0])
        self.assertTrue(all(s['active'] is None for s in services))
        for private in ('-1111-', 'private', 'example.invalid'):
            self.assertNotIn(private, json.dumps(data))

    def test_corrupt_class_does_not_imply_disabled(self):
        create(self.index, "INSERT INTO ZDATACLASS VALUES(3,x'0001'); INSERT INTO Z_3ENABLEDDATACLASSES VALUES(1,3);")
        self.assertIsNone(self.result()[0]['notes']['active'])
