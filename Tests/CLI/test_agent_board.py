import io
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
import agent_watch as watch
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
                  patch.object(agent_panes.hs,'_sessions',return_value={}),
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

    def test_bad_local_usage_and_steps_leave_the_tree_and_other_fields_intact(self):
        self.emit(input=0,cost=0.25)
        self.emit('b','a','read',input=8,output=5,cost=0.5)
        self.emit('c','b','work',output=0,cost=0)
        lead,child,worker = self.rows()
        with store.database(True) as db:
            db.execute("UPDATE activity SET steps='{' WHERE id=?",(lead['id'],))
            db.execute('UPDATE activity SET cost=1e999 WHERE id=?',(child['id'],))
        result = json.loads(json.dumps(board.command(['list',self.project]),allow_nan=False))
        self.assertEqual(result['rows'],[dict(lead,steps=[]),dict(child,cost=None),worker])
        with store.database() as db:
            self.assertEqual(db.execute('SELECT steps FROM activity WHERE id=?',(lead['id'],)).fetchone()[0],'{')
            self.assertEqual(db.execute('SELECT cost FROM activity WHERE id=?',(child['id'],)).fetchone()[0],float('inf'))

    def test_bad_step_does_not_erase_valid_steps_or_publish_internal_state(self):
        self.emit()
        valid = dict(at=20,label='확인 요청')
        steps = [None,dict(at=float('inf'),label='작업 중'),dict(at=10,label=42),
                 dict(valid,failure='denied'),dict(at=1,label='\ud800')]
        with store.database(True) as db:
            db.execute('UPDATE activity SET steps=?,input=1e999,output=-1',(json.dumps(steps),))
        row, = self.rows()
        self.assertEqual((row['steps'],row['input'],row['output']),([valid],None,None))

    def test_corrupt_steps_do_not_block_termination_or_later_stream_events(self):
        self.emit()
        names = 'bcdef0'
        for name in names:
            self.emit(name,'a','work',input=7)
        valid = dict(at=20,label='확인 요청')
        with store.database(True) as db:
            db.executemany('UPDATE activity SET steps=? WHERE id=?',[
                ('{}','b'*32),('{','c'*32),('['*1500+']'*1500,'d'*32),
                (json.dumps([None,dict(valid,failure='bogus'),dict(at=1,label='\ud800')]),'e'*32)])
            db.execute("UPDATE activity SET steps=CAST(x'ff' AS TEXT) WHERE id=?",('f'*32,))
        events = [self.event(name,'a','finish','done',output=3) for name in names]
        events.append(self.event(stage='stop',state='done'))
        stream = ('['*1500+']'*1500+'\n'+'\n'.join(map(json.dumps,events))).encode()
        with patch.object(board.os,'getppid',return_value=self.pid), \
                patch.object(board.os,'getcwd',return_value=self.project), \
                patch.object(board.sys,'stdin') as stdin:
            stdin.buffer = io.BytesIO(stream)
            board.command(['stream',str(self.pid)])
        lead,*children = self.rows()
        self.assertEqual(lead['state'],'done')
        self.assertEqual([(r['state'],r['input'],r['output']) for r in children],[('done',7,3)]*6)
        self.assertEqual([r['steps'][0]['label'] for r in children],['응답 종료']*6)
        steps = {row['id']:row['steps'] for row in children}
        self.assertEqual(steps['e'*32][1:],[valid])
        self.assertEqual(steps['0'*32][1]['label'],'작업 중')

    def test_bad_sequence_and_usage_do_not_drop_updates_or_stop(self):
        self.emit(input=7,cost=0.5)
        self.emit('b','a','work',input=5,output=2,cost=0.25)
        self.emit('c','a','work')
        with store.database(True) as db:
            db.execute("UPDATE activity SET seq=CAST(x'ff' AS TEXT) WHERE id=?",(self.lead,))
            db.execute("UPDATE activity SET seq=NULL,output=-1,cost=CAST(x'ff' AS TEXT) WHERE id=?",('b'*32,))
        self.emit('b','a','read',seq=4,input=3,output=2,cost=0.25)
        self.emit('b','a','read',seq=4,input=99)
        self.emit('b','a','finish','done',input=1,output=3,cost=0.5)
        self.emit(stage='stop',state='done',input=2,cost=0.25)
        lead,child,unfinished = self.rows()
        self.assertEqual((lead['state'],lead['input'],lead['cost']),('done',9,0.75))
        self.assertEqual((child['state'],child['input'],child['output'],child['cost']),('done',9,None,None))
        self.assertEqual(unfinished['state'],'interrupted')
        self.assertFalse(any(row['active'] for row in (lead,child,unfinished)))

    def test_damaged_sequence_does_not_recharge_a_replayed_activity(self):
        self.emit()
        self.emit('b','a','work',seq=7,input=25,cost=0.25)
        with store.database(True) as db:
            db.execute("UPDATE activity SET seq=CAST(x'ff' AS TEXT),steps=x'ff' WHERE id=?",('b'*32,))
        for seq in (7,1):
            self.emit('b','a','work',seq=seq,input=25,cost=0.25)
        self.emit('b','a','finish','done',seq=8,input=5,cost=0.05)
        _,child = self.rows()
        self.assertEqual((child['state'],child['input'],child['cost']),('done',30,0.30))
        board.command(['clear',self.project])
        self.emit('b','a','work',seq=1,input=7)
        self.assertEqual(self.rows()[1]['input'],7)

    def test_corrupt_overlap_history_does_not_hide_a_live_writer(self):
        self.emit()
        self.emit('b','a','edit',file='file.py')
        with store.database(True) as db:
            db.execute("UPDATE activity SET steps='{}' WHERE id=?",('b'*32,))
        self.emit('c','a','edit',file='file.py')
        _,first,second = self.rows()
        for writer in (first,second):
            self.assertTrue(writer['conflict'])
            self.assertEqual(writer['steps'][0]['label'],'동시 편집 · file.py')

    def test_bad_intermediate_parent_keeps_healthy_descendants_in_their_run(self):
        self.emit()
        self.emit('b','a')
        self.emit('c','b','read',input=4)
        self.emit('d','c','work')
        for invalid in ("'bogus'","CAST(x'ff' AS TEXT)"):
            with store.database(True) as db:
                db.execute(f'UPDATE activity SET state={invalid} WHERE id=?',('b'*32,))
            lead,child,worker = self.rows()
            self.assertEqual((child['id'],child['parent'],child['input']),('c'*32,lead['id'],4))
            self.assertEqual((worker['id'],worker['parent']),('d'*32,child['id']))
            with store.database() as db:
                self.assertEqual(db.execute('SELECT parent FROM activity WHERE id=?',('c'*32,)).fetchone()[0],'b'*32)

    def test_foreign_parent_does_not_link_or_retain_another_run(self):
        self.emit()
        self.emit('b','a')
        other = 'e'*32
        board.record(self.project,self.pid,dict(self.event('e',stage='stop',state='done'),run=other),self.birth)
        with store.database(True) as db:
            db.execute('UPDATE activity SET parent=? WHERE id=?',(other,'b'*32))
        rows = self.rows()
        self.assertEqual([(r['id'],r['parent']) for r in rows],[(self.lead,''),('b'*32,self.lead),(other,'')])
        board.command(['clear',self.project])
        self.assertEqual([r['id'] for r in self.rows()],[self.lead,'b'*32])

    def test_cycle_with_reused_worker_ids_has_one_finite_branch_per_run(self):
        for name in ('a','e'):
            self.lead = name*32
            self.emit(name)
            self.emit('b',name)
            self.emit('c','b')
        with store.database(True) as db:
            db.execute('UPDATE activity SET parent=? WHERE id=? AND run=?',('c'*32,'b'*32,self.lead))
        rows = self.rows()
        self.assertEqual(len({row['id'] for row in rows}),6)
        for name in ('a','e'):
            lead,first,second = [r for r in rows if r['run']==name*32]
            self.assertEqual((lead['parent'],first['parent'],second['parent']),('',lead['id'],first['id']))

    def test_process_reuse_and_project_replacement_do_not_inherit_activity(self):
        board.record(self.project,self.pid,self.event(),'other process')
        self.assertEqual(self.rows()[0]['state'],'interrupted')
        Path(self.project).rename(self.home/'old')
        Path(self.project).mkdir()
        self.assertEqual(self.rows(),[])

    def test_parallel_unknown_foreground_panes_leave_default_watch_when_they_exit(self):
        agents = [dict(agent='claude',agent_status='unknown',cwd=self.project,
                       pane_id=f'p{i}',terminal_id=f't{i}') for i in (1,2)]
        processes = {a['pane_id']:dict(shell_pid=10,foreground_process_group_id=pid,
                     foreground_processes=[dict(name='claude',pid=pid)]) for a,pid in zip(agents,(21,22))}
        starts = {pid:'Thu Jan  1 01:00:00 2026' for pid in (21,22)}
        agent_panes.hs._sessions.return_value = {'external':'socket'}

        def rpc(path,stamp,method,params):
            self.assertEqual(method,'pane.process_info')
            return dict(process_info=processes[params['pane_id']])

        def refresh():
            data = board.command(['list',self.project])
            self.assertEqual(data['issues'],[])
            panel.rows,_ = watch.normalize(data)
            return panel.visible()

        with patch.object(workspace_map,'inspect_session',return_value=('stamp',dict(agents=agents))), \
                patch.object(workspace_map,'rpc',side_effect=rpc), \
                patch.object(agent_panes.hs,'_birth',side_effect=lambda pid: starts.get(pid,'')), \
                patch.object(watch.curses,'curs_set',side_effect=watch.curses.error):
            panel = watch.Board(None,self.project,None,None)
            live = refresh()
            self.assertEqual(len({r['id'] for r in live}),2)
            self.assertEqual([(r['state'],r['active'],r['focusable']) for r in live],
                             [('unknown',True,False),('unknown',True,False)])
            agents[0]['agent_status'] = 'idle'
            processes['p1']['foreground_processes'][0]['name'] = 'sleep'
            remaining, = refresh()
            self.assertIn(remaining['id'],{r['id'] for r in live})
            self.assertEqual(remaining['state'],'unknown')
            processes['p1']['foreground_process_group_id'] = 10
            self.assertEqual(refresh(),[remaining])
            agents[1]['agent_status'] = 'done'
            self.assertEqual(refresh(),[])
            agents[1]['agent_status'] = 'unknown'
            starts.clear()
            with patch.object(os,'getpgid',side_effect=ProcessLookupError):
                self.assertEqual(refresh(),[])
            with patch.object(os,'getpgid',return_value=22):
                observed, = agent_panes.observe(self.project)[0]
                self.assertFalse(observed['pid'])  # no binding to a recorded run without process identity
                row, = refresh()
                self.assertEqual((row['state'],row['focusable'],row['started']),('unknown',False,0))
                agents[1]['agent_status'] = 'idle'
                row, = refresh()
                self.assertEqual((row['state'],row['active'],row['focusable']),('waiting',True,False))
            with patch.object(os,'getpgid',return_value=10):
                self.assertEqual(refresh(),[])
            for invalid in (-1, True, '22'):
                processes['p2']['foreground_process_group_id'] = invalid
                processes['p2']['foreground_processes'][0]['pid'] = invalid
                with self.subTest(invalid=invalid):
                    self.assertEqual(refresh(),[])
            processes['p2']['foreground_process_group_id'] = 10
            self.assertEqual(refresh(),[])
            self.assertEqual(panel.rows,[])

    @patch.object(agent_panes,'observe')
    def test_focus_is_bound_to_the_real_parent_and_server_generation(self,observe):
        self.emit()
        self.emit('b','a','ask','blocked')
        pane = dict(id='c'*64,pid=self.pid,kind='omp',terminal='one',focusable=True,state='running')
        observe.return_value = ([pane],[])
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
        (Path(self.project)/'loop').symlink_to('loop')
        self.emit(model='sk-PRIVATE',title='PRIVATE',prompt='PRIVATE')
        for path in ('../outside.py','link/app.py','/tmp/app.py','secrets.ts','private_key.py','.env','loop/app.py'):
            self.emit(stage='read',file=path)
        row, = self.rows()
        self.assertEqual(sum(step['label']=='파일 읽기' for step in row['steps']),7)
        self.assertEqual((row['model'],row['title'],row['file']),('','',''))
        self.assertNotIn('PRIVATE',json.dumps(row))
        self.assertTrue(all(step['label'] in ('시작','파일 읽기') for step in row['steps']))

    def test_status_line_can_arrive_before_session_start_without_resetting_a_busy_lead(self):
        store.claude_usage(self.project,self.pid,self.lead,self.lead,0,0,0)
        event = self.event(state='waiting',model='claude-sonnet-4')
        event['kind'] = 'claude'
        board.record(self.project,self.pid,event,self.birth)
        row, = self.rows()
        self.assertEqual((row['input'],row['cost'],row['model']),(0,0,'claude-sonnet-4'))
        self.assertEqual([step['label'] for step in row['steps']],['시작'])
        board.record(self.project,self.pid,dict(event,state='blocked',stage='ask'),self.birth)
        store.claude_usage(self.project,self.pid,self.lead,self.lead,120,7,0.02)
        store.claude_usage(self.project,self.pid,self.lead,self.lead,None,None,model='claude-opus-5-6')
        row, = self.rows()
        self.assertEqual((row['state'],row['stage'],row['input'],row['cost']),('blocked','확인 요청',120,0.02))
        self.assertEqual(row['model'],'claude-opus-5-6')

    def test_claude_child_names_and_late_usage_stay_with_the_right_worker(self):
        def emit(name,parent='',stage='start',state='running',**kwargs):
            event = self.event(name,parent,stage,state,**kwargs)
            event.update(kind='claude',role='scout' if parent else 'lead')
            board.record(self.project,self.pid,event,self.birth)
        emit('a')
        emit('b','a')
        emit('c','a')
        emit('c','a','read',file='Delivery/Batch.py')
        emit('b','a','read',file='Price/Batch.py')
        emit('b','a','read',file='Other/File.py')
        emit('b','a','finish','done')
        lead,first,second = self.rows()
        self.assertEqual((first['title'],second['title']),('조사 1 · Price','조사 2 · Delivery'))
        for _ in range(2):
            store.claude_usage(self.project,self.pid,self.lead,first['id'],10,2)
            store.claude_usage(self.project,self.pid,self.lead,self.lead,16,3,0.03)
        store.claude_usage(self.project,self.pid,self.lead,self.lead,5,0,0.04)
        store.claude_usage(self.project,self.pid,self.lead,self.lead,True,-1,float('nan'))
        store.claude_usage(self.project,os.getppid(),self.lead,self.lead,99,99,42)
        root,finished,other = self.rows()
        self.assertEqual([root[k] for k in ('input','output','cost','usageScope')],[5,0,0.04,'context'])
        self.assertEqual([finished[k] for k in ('input','output','cost','usageScope')],[10,2,None,'request'])
        self.assertEqual((finished['state'],finished['steps']),('done',first['steps']))
        self.assertEqual(other,second)
        board.command(['clear',self.project])
        store.claude_usage(self.project,self.pid,self.lead,first['id'],10,2)
        emit('d','a','read',file='private_key.py')
        self.assertEqual([r['title'] for r in self.rows()[1:]],['조사 2 · Delivery','조사 3'])

    def test_claude_delegation_failure_survives_other_work_and_exit_but_can_recover(self):
        def emit(state,stage,**kwargs):
            event = self.event(state=state,stage=stage,**kwargs)
            event['kind'] = 'claude'
            board.record(self.project,self.pid,event,self.birth)
        for reset in (dict(delegated=True),dict(newTurn=True),None):
            emit('running','denied')
            emit('running','read',file='file.py')
            emit('waiting','finish')
            self.assertEqual(self.rows()[0]['stage'],'승인 거부')
            if reset:
                emit('running','work',**reset)
                emit('waiting','finish')
                self.assertEqual(self.rows()[0]['stage'],'응답 종료')
        emit('done','stop')
        row, = self.rows()
        self.assertEqual((row['state'],row['stage']),('failed','승인 거부'))

    def test_real_isolated_omp_stream_and_malformed_input(self):
        env = dict(HOME=str(self.home),CFFIXED_USER_HOME=str(self.home))
        events = [self.event(),self.event('b','a','read',file='src/App.swift'),self.event('b','a','finish','done')]
        subprocess.run(['/usr/bin/python3','-I','-B',board.__file__,'stream',str(self.pid)],env=env,
                       cwd=self.project,input='invalid\n'+'\n'.join(map(json.dumps,events)),check=True,text=True,timeout=4)
        with patch.object(board.w,'STATE',self.home/'Library/Application Support/MARU WorkBench/packages'):
            lead,child = self.rows()
        self.assertTrue(lead['active'])
        self.assertEqual((child['state'],child['steps'][1]['label']),('done','파일 읽기 · src/App.swift'))

    def test_split_uses_calling_pane_even_when_another_tab_is_active(self):
        source = dict(pane_id='w1:p1',tab_id='w1:t1',workspace_id='w1',terminal_id='first')
        other = dict(source,pane_id='w1:p2',tab_id='w1:t2',terminal_id='second')
        panes = [source,other]
        snapshot = dict(focused_pane_id=other['pane_id'])
        inputs = []
        splits = []

        def request(path,stamp,method,params,timeout=3):
            if method=='pane.process_info':
                return dict(process_info=dict(pane_id=params['pane_id'],foreground_process_group_id=os.getpgrp()))
            if method=='pane.split':
                parent = params.get('target_pane_id',snapshot['focused_pane_id'])
                origin = next(p for p in panes if p['pane_id']==parent)
                splits.append((parent,params['direction'],params['focus']))
                created = dict(origin,pane_id=f'w1:p{len(panes)+1}',terminal_id=f'new{len(panes)}')
                panes.append(created)
                return dict(pane=created)
            self.assertEqual(method,'pane.send_input')
            inputs.append(params['pane_id'])
            return {}

        with patch.dict(os.environ,HERDR_ENV='1',HERDR_SOCKET_PATH='/tmp/herdr.sock',
                        HERDR_PANE_ID='w1:p1',HERDR_TAB_ID='w1:t1'), \
                patch.object(os,'isatty',return_value=True),patch.object(os,'tcgetpgrp',return_value=os.getpgrp()), \
                patch.object(workspace_map,'inspect_session',side_effect=lambda _: ('stamp',dict(snapshot,panes=panes[:]))), \
                patch.object(workspace_map,'_request',side_effect=request):
            board.command(['split','down'])
            snapshot['focused_pane_id'] = 'w1:p1'
            board.command(['split'])
            with patch.dict(os.environ,HERDR_TAB_ID='w1:t2'), self.assertRaises(ValueError):
                board.command(['split'])
        self.assertEqual(splits,[('w1:p1','down',False),('w1:p1','right',True)])
        self.assertEqual(inputs,['w1:p3','w1:p4'])
        self.assertEqual([p['tab_id'] for p in panes[2:]],['w1:t1','w1:t1'])

    def test_split_never_types_into_or_closes_a_reused_terminal(self):
        origin = dict(pane_id='w1:p1',tab_id='w1:t1',workspace_id='w1',terminal_id='term')
        snapshot = dict(panes=[origin],focused_pane_id='w1:p1')
        info = dict(process_info=dict(pane_id='w1:p1',foreground_process_group_id=os.getpgrp()))
        with patch.dict(os.environ,HERDR_ENV='1',HERDR_SOCKET_PATH='/tmp/herdr.sock',
                        HERDR_PANE_ID='w1:p1',HERDR_TAB_ID='w1:t1'), \
                patch.object(os,'isatty',return_value=True),patch.object(os,'tcgetpgrp',return_value=os.getpgrp()), \
                patch.object(workspace_map,'inspect_session',return_value=('stamp',snapshot)), \
                patch.object(workspace_map,'rpc',return_value=info), \
                patch.object(workspace_map,'_request',return_value=dict(pane=dict(origin,pane_id='w1:p2'))) as send:
            with self.assertRaises(ValueError):
                board.command(['split','right'])
            self.assertEqual([call.args[2] for call in send.call_args_list],['pane.split'])

    def test_split_requires_a_local_foreground_pane(self):
        with patch.object(workspace_map,'_request') as send:
            for args in (['split'],['split','down'],['split','unknown']):
                with self.assertRaises(ValueError):
                    board.command(args)
            send.assert_not_called()
