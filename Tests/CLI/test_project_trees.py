import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

import herdr_spaces
import project_trees as trees


class SprintTreeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        self.root = home/'Developer/si/repo'
        self.path = home/'feature tree'
        self.root.mkdir(parents=True)
        for key,value in [('HOME',home),('STATE',home/'state/packages')]:
            setting = patch.object(trees.w,key,value)
            setting.start()
            self.addCleanup(setting.stop)
        policy = patch.object(trees.studio,'policy',return_value={'projects':['si']})
        policy.start()
        self.addCleanup(policy.stop)
        sessions = patch.object(herdr_spaces,'live_snapshots',return_value=[])
        self.snapshots = sessions.start()
        self.addCleanup(sessions.stop)
        self.git = trees.agents.git
        self.git(self.root,'init','-b','main')
        self.git(self.root,'config','user.name','Tree Test')
        self.git(self.root,'config','user.email','worktree@example.invalid')
        self.commit(self.root,'base')
        self.git(self.root,'worktree','add','-b','feature',str(self.path))

    def commit(self,folder,text):
        (folder/'file').write_text(text+'\n')
        self.git(folder,'add','file')
        self.git(folder,'commit','-m',text)

    def inspect(self,*paths):
        return trees.related(self.root,trees.portfolio.worktrees(self.root),map(str,paths))

    def remove(self,token=None):
        return trees.action(self.root,trees.portfolio.worktrees(self.root),'remove',str(self.path),token)

    def database(self):
        db = trees.w.STATE.parent/'sprints/workspace.sqlite3'
        db.parent.mkdir(parents=True)
        connection = sqlite3.connect(db)
        self.addCleanup(connection.close)
        connection.execute('CREATE TABLE workspace_links(kind TEXT,id TEXT PRIMARY KEY,position INTEGER,payload BLOB NOT NULL)')
        return connection

    def test_status_requires_an_exact_selection_after_create_and_remove(self):
        root = str(self.root)
        selected = str(self.path)
        created = str(self.root.with_name('repo-topic'))
        plan = trees.main(['plan',root,'create','topic'])
        trees.main(['apply',root,'create','topic',plan['token']])
        refreshed = trees.main(['status',root,selected])
        self.assertEqual(refreshed['selected'],selected)
        self.assertEqual(refreshed['detail']['code']['branch'],'feature')
        self.assertEqual(trees.main(['status',root,created])['detail']['code']['branch'],'topic')
        plan = trees.main(['plan',root,'remove',created])
        trees.main(['apply',root,'remove',created,plan['token']])
        self.assertFalse(Path(created).exists())
        for args in (['status',root,created],['status',root,''],['diff',root,created],['plan',root,'terminal',created]):
            with self.subTest(args=args), self.assertRaisesRegex(ValueError,'워크트리'):
                trees.main(args)
        primary = trees.main(['status',root])
        self.assertEqual(primary['selected'],root)
        self.assertEqual(primary['detail']['code']['branch'],'main')

    def test_create_requires_a_first_commit_in_the_primary_tree(self):
        empty = self.root.with_name('empty')
        self.git(self.root,'init','-b','main',str(empty))
        with self.assertRaisesRegex(ValueError,'첫 커밋') as failure:
            trees.main(['plan',str(empty),'create','topic'])
        self.assertNotIn('fatal:',str(failure.exception))
        self.assertFalse(empty.with_name('empty-topic').exists())

    def test_head_is_a_version_conflict_and_detached_state_are_visible(self):
        main,feature = self.inspect(self.root,self.path)
        self.assertNotEqual(main['key'],feature['key'])
        self.assertEqual(main['revision'],feature['revision'])
        self.git(self.path,'branch','--set-upstream-to=main')
        self.commit(self.path,'feature edit')
        self.commit(self.root,'main edit')
        self.assertNotEqual(trees.portfolio.local_git(self.path,'merge','main').returncode,0)
        current, = self.inspect(self.path)
        self.assertEqual(current['key'],feature['key'])
        self.assertNotEqual(current['revision'],feature['revision'])
        self.assertEqual((current['count'],current['conflicts']),(1,1))
        self.assertIn('앞섬 1 · 뒤처짐 1',current['remote'])
        self.git(self.path,'merge','--abort')
        self.git(self.path,'switch','--detach')
        detached, = self.inspect(self.path)
        self.assertEqual(detached['branch'],'')
        self.assertEqual(detached['key'],feature['key'])
        with self.assertRaisesRegex(ValueError,'브랜치'):
            self.remove()

    def test_move_and_path_reuse_do_not_retarget_an_approval_or_a_link(self):
        feature, = self.inspect(self.path)
        token = self.remove()['token']
        old = self.path
        self.path = old.with_name('moved')
        self.git(self.root,'worktree','move',str(old),str(self.path))
        self.assertEqual(self.inspect(old),[])
        moved, = self.inspect(self.path)
        self.assertEqual(moved['key'],feature['key'])
        db = self.database()
        link = dict(kind='tree',key=feature['key'],path=str(old),project=str(self.root))
        with db:
            db.execute("INSERT INTO workspace_links VALUES ('tree','one',0,?)",(json.dumps(link).encode(),))
        with self.assertRaisesRegex(ValueError,'스프린트'):
            self.remove()
        self.git(self.root,'worktree','add','-b','replacement',str(old))
        self.path = old
        replacement, = self.inspect(old)
        self.assertNotEqual(replacement['key'],feature['key'])
        with self.assertRaisesRegex(ValueError,'스프린트'):
            self.remove(token)
        with db:
            db.execute('DELETE FROM workspace_links')
        with self.assertRaisesRegex(ValueError,'상태 변경'):
            self.remove(token)
        self.assertTrue(old.is_dir())

    def test_recreated_registration_with_same_name_and_commit_is_not_the_original(self):
        before, = self.inspect(self.path)
        token = self.remove()['token']
        self.git(self.root,'worktree','remove','--',str(self.path))
        self.git(self.root,'worktree','add',str(self.path),'feature')
        after, = self.inspect(self.path)
        self.assertEqual(after['revision'],before['revision'])
        self.assertNotEqual(after['key'],before['key'])
        with self.assertRaisesRegex(ValueError,'상태 변경'):
            self.remove(token)
        self.assertTrue(self.path.is_dir())

    def test_apply_rechecks_new_links_panes_and_session_failure_then_recovers(self):
        token = self.remove()['token']
        feature, = self.inspect(self.path)
        db = self.database()
        with db:
            db.execute("INSERT INTO workspace_links VALUES ('tree','one',0,?)",(json.dumps(dict(feature,kind='tree')).encode(),))
        with self.assertRaisesRegex(ValueError,'스프린트'):
            self.remove(token)
        with db:
            db.execute('DELETE FROM workspace_links')
        self.snapshots.return_value = [dict(panes=[],agents=[]),dict(panes=[dict(cwd=str(self.path/'nested'))],agents=[])]
        with self.assertRaisesRegex(ValueError,'Herdr'):
            self.remove(token)
        self.snapshots.side_effect = ValueError('offline')
        with self.assertRaisesRegex(ValueError,'offline'):
            self.remove(token)
        self.assertTrue(self.path.is_dir())
        self.snapshots.side_effect = None
        self.snapshots.return_value = [dict(panes=[dict(cwd=str(self.path)+'-other')],agents=[])]
        self.remove(token)
        self.assertFalse(self.path.exists())
        self.assertEqual(self.git(self.root,'rev-parse','feature'),feature['revision'])
