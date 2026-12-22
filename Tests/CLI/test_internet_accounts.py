import json
import plistlib
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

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

    def test_corrupt_class_does_not_imply_disabled(self):
        create(self.index, "INSERT INTO ZDATACLASS VALUES(3,x'0001'); INSERT INTO Z_3ENABLEDDATACLASSES VALUES(1,3);")
        self.assertIsNone(self.result()[0]['notes']['active'])
