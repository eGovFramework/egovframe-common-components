import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import agent_activity as store
import agent_board as board
import agent_panes
import relay
import workspace_map


class AgentBoard(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.project = str(self.home/'project')
        Path(self.project).mkdir()
        self.lead = 'a'*32
        self.pid = os.getpid()
        self.birth = store.births([self.pid])[self.pid]
        for p in (patch.multiple(board.w, HOME=self.home, STATE=self.home/'state/packages'),
                  patch.object(relay,'ROOT',self.home/'relay'),
                  patch.object(agent_panes,'observe',return_value=([],[])),
                  patch.dict(os.environ,HERDR_ENV='0')):
            p.start()
            self.addCleanup(p.stop)

    def event(self, name='a', parent='', stage='start', state='running', **values):
        return dict(id=name*32,run=self.lead,parent=parent*32,kind='omp',role='worker' if parent else 'lead',
                    stage=stage,state=state,**values)

    def emit(self,*args,**values):
        board.record(self.project,self.pid,self.event(*args,**values),self.birth)

    def rows(self):
        return board.snapshot(self.project)['rows']

    def test_parallel_events_aggregate_once_and_overlap_survives_short_edits(self):
        self.emit()
        self.emit('b','a','edit',file='src/Main.swift',seq=1,input=8,cost=0.5)
        self.emit('b','a','edit',file='src/Main.swift',seq=1,input=99,cost=9)
        self.emit('c','a','write',file='src/main.swift')
        self.emit('d','c','read',file='src/Main.swift')
        lead,first,second,reader = self.rows()
        self.assertEqual([r['conflict'] for r in (lead,first,second,reader)],[False,True,True,False])
        self.assertEqual((first['input'],first['cost'],reader['parent']),(8,0.5,second['id']))
        self.emit('b','a','finish','done',output=5)
        self.emit('c','a','finish','done')
        self.emit('b','a','work',seq=20)
        rows = self.rows()
        self.assertEqual([r['active'] for r in rows],[True,False,False,True])
        self.assertFalse(any(r['conflict'] for r in rows))
        for r in rows[1:3]:
            self.assertTrue(any('동시 편집' in s['label'] for s in r['steps']))
        board.command(['clear',self.project])
        self.assertEqual([r['id'] for r in self.rows()],[self.lead,second['id'],reader['id']])
        self.emit('a','','stop','done')
        self.assertEqual(self.rows()[-1]['state'],'interrupted')
        board.command(['clear',self.project])
        self.assertEqual(self.rows(),[])

    def test_process_reuse_and_project_replacement_do_not_inherit_activity(self):
        board.record(self.project,self.pid,self.event(),'other process')
        self.assertEqual(self.rows()[0]['state'],'interrupted')
        Path(self.project).rename(self.home/'old')
        Path(self.project).mkdir()
        self.assertEqual(self.rows(),[])

    def test_focus_is_bound_to_the_real_parent_and_server_generation(self):
        self.emit()
        self.emit('b','a','ask','blocked')
        pane = dict(id='c'*64,pid=self.pid,kind='omp',terminal='one',focusable=True,state='running')
        agent_panes.observe.return_value = ([pane],[])
        lead,child = self.rows()
        self.assertEqual((lead['terminal'],child['parent'],child['run']),('one',lead['id'],lead['id']))
        self.assertNotIn('pid',lead)
        with patch.object(agent_panes,'focus') as focus:
            board.focus(self.project,child['id'])
            focus.assert_called_once_with(self.project,pane['id'])
            pane.update(id='e'*64,terminal='replaced')
            with self.assertRaises(ValueError):
                board.focus(self.project,child['id'])
            self.assertEqual(focus.call_count,1)

    def test_out_of_project_paths_and_secrets_do_not_reach_the_board(self):
        (Path(self.project)/'link').symlink_to(self.home)
        self.emit(model='sk-PRIVATE',title='PRIVATE',prompt='PRIVATE')
        for path in ('../outside.py','link/app.py','/tmp/app.py','secrets.ts','private_key.py','.env'):
            self.emit(stage='read',file=path)
        row, = self.rows()
        self.assertEqual((row['model'],row['title'],row['file']),('','',''))
        self.assertNotIn('PRIVATE',json.dumps(row))
        self.assertTrue(all(step['label'] in ('시작','파일 읽기') for step in row['steps']))

    def test_real_isolated_omp_stream_and_malformed_input(self):
        env = dict(HOME=str(self.home),CFFIXED_USER_HOME=str(self.home))
        events = [self.event(),self.event('b','a','read',file='src/App.swift'),self.event('b','a','finish','done')]
        subprocess.run(['/usr/bin/python3','-I','-B',board.__file__,'stream',str(self.pid)],env=env,
                       cwd=self.project,input='invalid\n'+'\n'.join(map(json.dumps,events)),check=True,text=True,timeout=4)
        with patch.object(board.w,'STATE',self.home/'Library/Application Support/MARU WorkBench/packages'):
            lead,child = self.rows()
        self.assertTrue(lead['active'])
        self.assertEqual((child['state'],child['steps'][1]['label']),('done','파일 읽기 · src/App.swift'))

    def test_split_requires_a_local_foreground_pane(self):
        with patch.object(workspace_map,'_request') as send:
            for args in (['split'],['split','down'],['split','unknown']):
                with self.assertRaises(ValueError):
                    board.command(args)
            send.assert_not_called()
