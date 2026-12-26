"""Exercise the installed Sprint guard and Relay journal against disposable data only."""
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from uuid import uuid4


def snapshot(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Never create a missing source or overwrite an existing database.
    with closing(sqlite3.connect(source.as_uri() + '?mode=ro', uri=True)) as db:
        destination.touch(mode=0o600, exist_ok=False)
        with closing(sqlite3.connect(destination)) as copy:
            db.backup(copy)
            if copy.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
                raise ValueError('Database integrity check failed')


def seed_sprint(file, project):
    file.parent.mkdir(parents=True)
    task = dict(id=str(uuid4()).upper(), project=str(project), title='복구 시험',
                criteria='', next='', status='대기', sourceIDs=[], updated=0)
    link = dict(id=str(uuid4()).upper(), taskID=task['id'], project=str(project),
                kind='tree', key='fixture', revision='a' * 40, label='시험',
                path=str(project / 'tree'), updated=0)
    with closing(sqlite3.connect(file)) as db, db:
        db.executescript('''
            PRAGMA user_version=1;
            CREATE TABLE revision (id INTEGER PRIMARY KEY CHECK(id=1), generation INTEGER NOT NULL);
            INSERT INTO revision VALUES (1,1);
            CREATE TABLE records (kind TEXT, id TEXT, position INTEGER, payload BLOB NOT NULL, PRIMARY KEY(kind,id));
            CREATE TABLE workspace_links (kind TEXT, id TEXT PRIMARY KEY, position INTEGER, payload BLOB NOT NULL);
        ''')
        db.execute("INSERT INTO records VALUES ('task',?,0,?)", (task['id'], json.dumps(task).encode()))
        db.execute("INSERT INTO workspace_links VALUES ('tree',?,0,?)", (link['id'], json.dumps(link).encode()))
    return task, link


class InstalledRecovery(unittest.TestCase):
    def test_restore(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.addCleanup(os.environ.__setitem__, 'HOME', os.environ['HOME'])
        os.environ['HOME'] = str(Path(scratch.name).resolve())
        import project_trees
        from relay_journal import Journal

        state = Path.home() / 'Library/Application Support/MARU WorkBench'
        self.assertEqual(project_trees.w.STATE.parent, state)
        project = state.parent / '시험 프로젝트'
        sprint = Path('sprints/workspace.sqlite3')
        relay = Path('relay/sessions.sqlite3')
        source = state.parent / 'original'
        backup = state.parent / 'backup'
        self.assertFalse(state.exists())
        with project_trees.sprint_guard(project / 'tree', 'fixture'):
            self.assertFalse((state / sprint).exists())
        self.assertEqual(Journal(source / relay).sessions(), [])
        session = Journal(source / relay).new(project, 'codex', 'openai-codex/gpt-5')
        task, link = seed_sprint(source / sprint, project)
        for file in (sprint, relay):
            snapshot(source / file, backup / file)
            (source / file).unlink()
            snapshot(backup / file, state / file)
            with self.assertRaises(FileExistsError):
                snapshot(backup / file, state / file)

        with closing(sqlite3.connect((state / sprint).as_uri() + '?mode=ro', uri=True)) as db:
            payload, = db.execute("SELECT payload FROM records WHERE kind='task' AND id=?", (link['taskID'],)).fetchone()
            self.assertEqual(json.loads(payload), task)
        with project_trees.sprint_guard(project / 'other', 'other'):
            self.assertEqual(Journal(state / relay).get(session['id']), session)
        with self.assertRaisesRegex(ValueError, '스프린트 연결을 검토'):
            with project_trees.sprint_guard(project / 'tree', link['key']):
                self.fail('Restored worktree was not protected')


if __name__ == '__main__':
    resources = Path.home() / 'Applications/MARU WorkBench.app/Contents/Resources'
    if not (resources / 'project_trees.py').is_file() or not (resources / 'relay_journal.py').is_file():
        sys.exit('Installed WorkBench readers not found')
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(resources))
    unittest.main()
