from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import unittest
from unittest.mock import patch

import relay
import relay_timeline
import sprint_guard
import test_relay


class RelayTimeline(unittest.TestCase):
    def setUp(self):
        test_relay.ManagedSession.setUp(self)
        self.request = dict(project=self.project,terminal='terminal')

    def launch(self, resume=False):
        request = dict(self.request,id=self.sid) if resume else self.request
        token = relay.main('resume-plan' if resume else 'plan',request)['token']
        reply = relay.main('resume' if resume else 'launch',dict(request,token=token))
        self.parent = reply['execution']
        self.sid = self.db.timeline(self.project)[0]['session']
        return self.parent

    def emit(self,event,sequence,**fields):
        with relay.lock(relay.ROOT/self.sid/'active'):
            return relay.main('event',dict(id=self.sid,project=self.project,event=event,parent=self.parent,
                                          sequence=sequence,assignment=fields.get('agent',self.parent),**fields))

    def runs(self):
        return sprint_guard.main('timeline',self.request)

    def test_parallel_delegations_keep_independent_clocks_and_no_private_payload(self):
        self.launch()
        self.emit('start',1)
        name = 'a'*64
        child = self.emit('subagent',2,role='worker',agent=name)['model']
        provider,model = child.split('/',1)
        for key in ('b'*64,'c'*64):
            self.emit('check',1,role='worker',agent=key,definition=name,provider=provider,model=model)
        self.emit('tool',5,role='worker',agent='b'*64,name='ask',phase='before',ref='private-path')
        self.emit('tool',5,role='worker',agent='b'*64,name='write',phase='after')
        self.emit('tool',3,role='worker',agent='b'*64,name='write',phase='after')
        self.emit('finish',2,role='worker',agent='c'*64,state='completed')
        rows = self.runs()
        lead,first,second = rows[0]['agents']
        self.assertEqual((lead['assignment'],lead['stage']),(self.parent,'ready'))
        self.assertEqual((first['stage'],first['role'],first['model']),('question','worker',child))
        self.assertEqual([s['sequence'] for s in first['steps']],[5,1])
        self.assertEqual(second['status'],'reported')
        for private in (self.sid,self.project,'private-path','goal','summary','tty'):
            self.assertNotIn(private,json.dumps(rows,ensure_ascii=False))

    def worker(self, key='b'*64):
        self.emit('start',1)
        definition = 'a'*64
        provider,model = self.emit('subagent',2,role='worker',agent=definition)['model'].split('/',1)
        fields = dict(role='worker',agent=key,provider=provider,model=model)
        self.emit('check',1,definition=definition,**fields)
        return fields

    def test_usage_is_summed_once_per_assignment(self):
        self.launch()
        fields = self.worker()
        other = dict(fields,agent='c'*64)
        self.emit('check',1,definition='a'*64,**other)
        work = dict(summary='도구 작업 진행 중',goal='오류 수정')
        self.emit('record',2,input=10,output=5,estimated=0.25,**work,**fields)
        self.emit('record',2,input=999,output=999,estimated=9,**work,**fields)  # replay
        self.emit('record',1,input=999,**work,**fields)  # stale
        self.emit('record',3,input=1,output=2,**work,**fields)
        self.emit('record',2,input=7,**work,**other)
        lead,first,second = self.runs()[0]['agents']
        self.assertEqual((first['input'],first['output'],first['cost'],first['title']),(11,7,0.25,'오류 수정'))
        self.assertEqual((second['input'],second.get('output'),second.get('cost')),(7,None,None))
        self.assertFalse({'input','output','cost','title','tool','file','editing'} & set(lead))

        totals = next(row for row in self.db.metrics() if row['runs'])
        for usage in (totals,totals['models'][0]):
            self.assertEqual((usage['runs'],usage['input'],usage['output']),(3,18,7))

    def test_duplicate_blocked_and_late_reports_never_charge_or_reopen(self):
        self.launch()
        provider,model = self.db.get(self.sid)['model'].split('/',1)
        values = dict(provider=provider,model=model,input=8,estimated=0.125,outcome='success')
        request = dict(id=self.sid,project=self.project,event='record',parent=self.parent,
                       assignment=self.parent,sequence=1,**values)
        with relay.lock(relay.ROOT/self.sid/'active'), ThreadPoolExecutor(2) as pool:
            replies = list(pool.map(lambda _:relay.main('event',dict(request)),range(2)))
            self.assertEqual(sum(r.get('ok',False) for r in replies),1)
            with self.assertRaises(ValueError):
                relay.main('event',dict(id=self.sid,project=self.project,event='record',**values))
        saved = self.db.get(self.sid)
        for invalid in (0, -1, True, 2**53):
            with self.assertRaises(ValueError):
                self.emit('record',invalid,**values)
        with self.assertRaises(ValueError):
            self.emit('record',2,blocked=True,**values)
        with self.assertRaises(ValueError):
            self.emit('record',2,agent='a'*64,**values)
        self.assertEqual(self.db.get(self.sid),saved)
        self.emit('finish',2,outcome='success')
        final = self.db.get(self.sid)
        self.assertEqual(final['state'],'completed')
        self.assertIn('blocked',self.emit('record',3,**values))
        self.assertIn('blocked',self.emit('turn',4))
        self.assertIn('blocked',self.emit('finish',5,outcome='failed'))
        self.assertEqual(self.db.get(self.sid),final)
        agent, = self.runs()[0]['agents']
        self.assertEqual((agent['stage'],agent['input'],agent['cost']),('closed_success',8,0.125))
        totals = next(row for row in self.db.metrics() if row['runs'])
        self.assertEqual((totals['runs'],totals['input'],totals['estimated']),(1,8,0.125))
        self.assertEqual(totals['models'][0]['input'],8)

    def test_memo_replays_cannot_revert_edits_resurrect_deletions_or_close_the_run(self):
        self.launch()
        self.emit('tool',1,name='bash',phase='before',unsafe=True)
        tool, = self.runs()[0]['agents']
        self.emit('memo',2,goal='이전 메모')
        self.emit('memo',3,goal='새 메모',approved=True,summary='무시할 값')
        for seq in (2,3):
            self.assertIn('blocked',self.emit('memo',seq,goal='이전 메모'))
        self.assertEqual(self.db.get(self.sid)['memoGoal'],'새 메모')
        self.assertEqual(self.db.sessions()[0]['summary'],'새 메모')
        self.assertIn('새 메모',self.db.context(self.sid))
        self.assertIn('blocked',self.emit('tool',3,name='bash',phase='after',unsafe=True))
        self.assertIn('blocked',self.emit('finish',2,state='completed'))
        self.assertTrue(self.db.get(self.sid)['unsafe'])
        self.assertEqual(self.db.get(self.sid)['approvals'],1)
        self.emit('memo',4,goal='')
        self.db = relay.Journal(relay.ROOT/'sessions.sqlite3')
        self.assertIn('blocked',self.emit('memo',3,goal='새 메모'))
        self.assertNotIn('새 메모',self.db.context(self.sid))
        self.assertEqual(self.db.get(self.sid)['memoGoal'],'')
        agent, = self.runs()[0]['agents']
        self.assertEqual(agent,dict(tool,sequence=4))
        with self.db._db(True) as db:
            db.execute('UPDATE assignments SET sequence=1 WHERE parent=?',(self.parent,))
        self.assertIn('blocked',self.emit('memo',4,goal='되살리지 않기'))
        with self.assertRaisesRegex(ValueError,'인계 메모'):
            self.emit('memo',5,goal='password=synthetic')
        self.assertTrue(self.emit('memo',5,goal='다음 메모')['ok'])
        self.emit('tool',6,name='bash',phase='after',unsafe=True)
        self.assertFalse(self.db.get(self.sid)['unsafe'])
        self.assertIn('blocked',self.emit('memo',6,goal=''))
        provider,model = self.db.get(self.sid)['model'].split('/',1)
        self.emit('record',7,provider=provider,model=model,outcome='success',input=12)
        self.emit('memo',8,goal='확정 메모')
        self.emit('finish',9,outcome='success')
        for seq in (5,10):
            self.assertIn('blocked',self.emit('memo',seq,goal=''))
        final = self.db.get(self.sid)
        self.assertEqual((final['state'],final['memoGoal']),('completed','확정 메모'))
        self.assertEqual(sum(row['input'] for row in self.db.metrics()),12)

    def test_memo_clock_is_local_to_its_launch(self):
        first = self.launch()
        sid = self.sid
        self.emit('memo',40,goal='첫 번째 실행')
        second = self.launch()
        self.assertNotEqual(first,second)
        self.assertTrue(self.emit('memo',1,goal='다른 실행')['ok'])
        self.assertEqual(self.db.get(sid)['memoGoal'],'첫 번째 실행')
        self.assertEqual(self.db.get(self.sid)['memoGoal'],'다른 실행')
        self.assertEqual(self.db.handoff(first)['agents'][0]['sequence'],40)
        self.assertEqual(self.db.handoff(second)['agents'][0]['sequence'],1)

    def test_damaged_cursor_uses_retained_stages_without_replaying_or_losing_finish(self):
        self.launch()
        fields = self.worker()
        self.emit('record',8,input=4,estimated=0.5,**fields)
        with self.db._db(True) as db:
            db.execute("UPDATE assignments SET sequence=CAST(x'ff' AS TEXT)")
        lead,child = self.runs()[0]['agents']
        self.assertEqual((lead['sequence'],child['sequence'],child['input']),(1,8,4))
        for seq in (3,8):
            self.assertIn('blocked',self.emit('record',seq,input=9,estimated=1,**fields))
        self.emit('record',9,input=2,estimated=0.25,outcome='success',**fields)
        self.emit('finish',10,outcome='success',**fields)
        self.assertIn('blocked',self.emit('record',11,input=9,**fields))
        provider,model = self.db.get(self.sid)['model'].split('/',1)
        self.emit('record',3,provider=provider,model=model,outcome='success',expectedChildren=1)
        with self.db._db(True) as db:
            db.execute("UPDATE assignments SET sequence=CAST(x'ff' AS TEXT) WHERE assignment=?",(self.parent,))
        self.emit('finish',4,outcome='success',expectedChildren=1)
        lead,child = self.runs()[0]['agents']
        self.assertEqual((lead['stage'],lead['sequence']),('closed_success',4))
        self.assertEqual((child['stage'],child['input'],child['cost']),('closed_success',6,0.75))
        self.assertEqual(sum(row['input'] for row in self.db.metrics()),6)
        self.assertEqual(self.db.get(self.sid)['state'],'completed')

    def test_interrupt_before_first_event_consumes_the_pending_approval(self):
        self.launch()
        self.assertTrue(self.runs()[0]['active'])
        with self.assertRaisesRegex(ValueError,'중단'):
            with relay.approved_session(self.db,relay.ROOT/self.sid,self.sid):
                raise ValueError('중단')
        run, = self.runs()
        self.assertFalse(run['active'] or run['focusable'])
        self.assertEqual(run['agents'][0]['status'],'disconnected')
        self.assertEqual(self.db.get(self.sid)['state'],'interrupted')
        self.launch(resume=True)
        new,old = self.runs()
        self.assertTrue(new['active'])
        self.assertFalse(old['active'])

    def test_duplicate_tool_and_stale_failure_do_not_change_safety_or_routing(self):
        self.launch()
        fields = self.worker()
        tool = dict(name='bash',unsafe=True,approved=True,phase='before')
        self.emit('tool',5,**tool)
        self.emit('tool',5,**tool)
        self.emit('tool',4,name='bash',unsafe=True,phase='after')
        self.assertTrue(self.db.get(self.sid)['unsafe'])
        self.emit('tool',6,name='bash',unsafe=True,phase='after')
        self.assertFalse(self.db.get(self.sid)['unsafe'])
        self.assertEqual(self.db.get(self.sid)['approvals'],2)
        lead = self.db.get(self.sid)['model']
        provider,model = lead.split('/',1)
        self.assertIn('blocked',self.emit('failure',5,provider=provider,model=model,kind='network'))
        self.assertEqual(self.db.get(self.sid)['model'],lead)
        self.assertFalse((relay.ROOT/self.sid/'cooldown.json').exists())
        self.emit('finish',7,state='completed')
        self.assertIn('blocked',self.emit('record',2,input=5,**fields))
        self.assertFalse(any(row['runs'] for row in self.db.metrics()))

    def board(self, live=True):
        import agent_board
        if not live:
            return {r['id']:r for r in agent_board._managed(self.runs())}
        with relay.lock(relay.ROOT/self.sid/'active'):
            return {r['id']:r for r in agent_board._managed(self.runs())}

    def test_agent_board_links_child_to_parent_with_usage_and_pending_question(self):
        self.launch()
        fields = self.worker()
        self.emit('record',2,input=10,output=5,estimated=0.25,summary='도구 작업 진행 중',goal='오류 수정',**fields)
        self.emit('tool',3,name='ask',phase='before',ref='private-path',**fields)
        rows = self.board()
        lead,child = rows[self.parent],rows[fields['agent']]
        self.assertEqual((lead['parent'],lead['run'],lead['state']),('',self.parent,'waiting'))
        self.assertEqual((child['parent'],child['run'],child['role']),(self.parent,self.parent,'worker'))
        self.assertEqual((child['state'],child['stage'],child['title']),('blocked','확인 요청','오류 수정'))
        self.assertEqual((child['input'],child['output'],child['cost']),(10,5,0.25))
        self.assertTrue(child['active'])
        self.assertEqual((child['file'],child['editing']),('',False))
        self.assertFalse({'input','output','cost'} & set(lead))
        for private in (self.sid,self.project,'private-path'):
            self.assertNotIn(private,json.dumps(rows,ensure_ascii=False))

    def test_corrupt_cost_is_unknown_without_losing_activity_or_changing_totals(self):
        import agent_board
        self.launch()
        fields = self.worker()
        self.emit('record',2,input=10,output=5,estimated=0.25,**fields)
        provider,model = self.db.get(self.sid)['model'].split('/',1)
        self.emit('record',3,input=8,estimated=0.5,provider=provider,model=model)
        totals = self.db.metrics()
        with self.db._db(True) as db:
            db.execute('UPDATE assignment_metrics SET cost=1e999 WHERE assignment=?',(fields['agent'],))
        lead,child = json.loads(json.dumps(self.runs(),allow_nan=False))[0]['agents']
        self.assertEqual(lead['cost'],0.5)
        self.assertNotIn('cost',child)
        with patch('agent_panes.observe',return_value=([],[])), patch.object(agent_board.activity,'rows',return_value=[]):
            result = agent_board.command(['list',self.project])
        rows = {r['id']:r for r in json.loads(json.dumps(result,allow_nan=False))['rows']}
        child = rows[fields['agent']]
        self.assertEqual((child['parent'],child['input'],child['output']),(self.parent,10,5))
        self.assertNotIn('cost',child)
        self.assertEqual(rows[self.parent]['cost'],0.5)
        self.assertEqual(self.db.metrics(),totals)
        with self.db._db() as db:
            self.assertEqual(db.execute('SELECT cost FROM assignment_metrics WHERE assignment=?',
                                        (fields['agent'],)).fetchone()[0],float('inf'))

    def test_later_usage_preserves_unknown_assignment_totals_and_valid_counters(self):
        self.launch()
        worker = self.worker()
        self.emit('tool',2,name='read',phase='before',**worker)
        self.emit('record',3,input=10,output=5,estimated=0.25,**worker)
        self.emit('record',4,input=2,output=1,estimated=0.5,**worker)
        child = self.board()[worker['agent']]
        self.assertEqual((child['input'],child['output'],child['cost']),(12,6,0.75))
        with self.db._db(True) as db:
            db.execute("UPDATE assignment_metrics SET cost=CAST(x'ff' AS TEXT),output=-1 WHERE assignment=?",
                       (worker['agent'],))
        for seq in (5,6):
            self.emit('record',seq,input=2,output=3,estimated=0.25,**worker)
            child = self.board()[worker['agent']]
            self.assertNotIn('cost',child)
            self.assertNotIn('output',child)
        self.assertEqual(child['input'],16)

    def test_invalid_utf8_is_isolated_to_the_cost_step_or_incomplete_run(self):
        import agent_board
        previous = self.launch()
        current = self.launch()
        worker = self.worker()
        self.emit('record',2,input=10,output=5,estimated=0.25,**worker)
        broken = self.launch()
        with self.db._db(True) as db:
            db.execute("UPDATE assignment_metrics SET cost=CAST(x'ff' AS TEXT) WHERE assignment=?",(worker['agent'],))
            db.execute("UPDATE stages SET stage=CAST(x'ff' AS TEXT) WHERE assignment=? AND sequence=1",(worker['agent'],))
            db.execute("UPDATE assignments SET stage=CAST(x'ff' AS TEXT) WHERE assignment=?",(broken,))
        runs = json.loads(json.dumps(self.runs(),allow_nan=False))
        self.assertEqual([run['id'] for run in runs],[current,previous])
        lead,child = runs[0]['agents']
        self.assertEqual((lead['assignment'],child['assignment']),(current,worker['agent']))
        self.assertEqual([step['sequence'] for step in child['steps']],[2])
        self.assertNotIn('cost',child)
        with patch('agent_panes.observe',return_value=([],[])), patch.object(agent_board.activity,'rows',return_value=[]):
            result = agent_board.command(['list',self.project])
        rows = {r['id']:r for r in result['rows']}
        self.assertEqual(set(rows),{previous,current,worker['agent']})
        row = rows[worker['agent']]
        self.assertEqual((row['parent'],row['input'],row['output']),(current,10,5))
        self.assertNotIn('cost',row)
        with self.db._db() as db:
            for table,column in [('assignment_metrics','cost'),('stages','stage'),('assignments','stage')]:
                count = db.execute(f"SELECT count(*) FROM {table} WHERE typeof({column})='text' AND hex({column})='FF'")
                self.assertEqual(count.fetchone()[0],1,table)

    def test_missing_lead_keeps_worker_history_without_terminal_authority(self):
        self.launch()
        worker = self.worker()
        self.emit('record',2,input=7,output=3,**worker)
        folder = relay.ROOT/self.sid
        path = folder/'scope.json'
        relay.store(path,dict(relay.read(path),tty='/dev/ttys009',owner=2345))
        with self.db._db(True) as db:
            db.execute('DELETE FROM assignments WHERE assignment=?',(self.parent,))
        with relay.lock(folder/'active'):
            run, = self.runs()
            child, = run['agents']
            self.assertEqual((child['assignment'],child['role'],child['input']),(worker['agent'],'worker',7))
            self.assertFalse(run['active'] or run['focusable'])
            with patch.object(relay_timeline.subprocess,'run') as process, self.assertRaises(ValueError):
                relay_timeline.focus(self.db,self.project,self.parent)
            process.assert_not_called()
            import agent_board
            with patch('agent_panes.observe',return_value=([],[])):
                result = agent_board.command(['list',self.project])
                row, = result['rows']
                self.assertEqual((row['id'],row['run'],row['parent'],row['role'],row['input']),
                                 (worker['agent'],self.parent,'','worker',7))
                self.assertFalse(row['active'] or row['focusable'])
                with self.assertRaises(ValueError):
                    agent_board.focus(self.project,row['id'])

    def test_invalid_assignment_never_turns_partial_run_into_success(self):
        previous = self.launch()
        self.launch()
        fields = self.worker()
        with self.db._db(True) as db:
            db.execute("UPDATE assignments SET stage='closed_success' WHERE assignment=?",(self.parent,))
            db.execute('UPDATE assignments SET updated=1e999 WHERE assignment=?',(fields['agent'],))
        self.assertEqual([run['id'] for run in self.runs()],[previous])

    def test_agent_board_marks_lost_connection_interrupted_and_inactive(self):
        self.launch()
        fields = self.worker()
        self.assertTrue(self.board()[fields['agent']]['active'])
        for row in self.board(live=False).values():
            self.assertEqual((row['state'],row['stage'],row['active']),('interrupted','연결 끊김',False))

    def test_tool_file_and_editing_only_for_verified_source_files(self):
        self.launch()
        fields = self.worker()
        def last(sequence, name, phase, ref=''):
            self.emit('tool',sequence,name=name,phase=phase,ref=ref,**fields)
            with relay.lock(relay.ROOT/self.sid/'active'):
                return self.runs()[0]['agents'][1]
        agent = last(2,'write','before','Sources/app.py')
        self.assertEqual((agent['tool'],agent['file'],agent['editing']),('write','Sources/app.py',True))
        agent = last(3,'write','after','Sources/app.py')
        self.assertEqual((agent['file'],agent['editing']),('Sources/app.py',False))
        agent = last(4,'read','before','Sources/read.ts')
        self.assertEqual((agent['tool'],agent['file'],agent['editing']),('read','Sources/read.ts',False))
        for number,bad in enumerate(('/etc/passwd.py','../a.py','.env.py','src/secret.py','notes.txt','a:1.py'),5):
            agent = last(number,'edit','before',bad)
            self.assertEqual(('file' in agent,agent['editing']),(False,False),bad)
        agent = last(30,'bash','before','Sources/app.py')
        self.assertEqual((agent['tool'],'file' in agent,agent['editing']),('bash',False,False))

    def test_journal_drops_unsafe_metric_values(self):
        self.launch()
        fields = self.worker()
        model = fields['model']
        self.db.advance(self.sid,self.parent,fields['agent'],90,'working','worker',fields['provider']+'/'+model,
                        dict(input=-1,output=float('nan'),cost=float('inf'),title='임의 요약',
                             tool='rm',file='/abs/a.py',editing=True))
        agent = self.db.timeline(self.project)[0]['agents'][1]
        self.assertFalse({'input','output','cost','title','tool','file'} & set(agent))
        self.assertFalse(agent['editing'])

    def test_pending_is_not_failure_and_only_a_confirmed_switch_is_retained(self):
        self.launch()
        self.emit('start',1)
        definition = 'a'*64
        route = self.emit('subagent',2,role='worker',agent=definition)
        first, second = route['priority'][:2]
        fields = dict(agent='b'*64,role='worker')
        provider,model = first.split('/',1)
        self.emit('check',1,definition=definition,provider=provider,model=model,**fields)
        self.emit('record',2,provider=provider,model=model,retryReason='network',**fields)
        with relay.lock(relay.ROOT/self.sid/'active'):
            pending = self.runs()[0]['agents'][1]
            self.assertEqual((pending['status'],pending['stage'],pending['switches']),('running','pending_network',[]))
            with patch.object(relay_timeline.time,'time',return_value=pending['updated']+61):
                self.assertEqual(self.runs()[0]['agents'][1]['status'],'failed')
        p,m = second.split('/',1)
        self.emit('check',3,provider=p,model=m,fallbackFrom=first,**fields)
        self.emit('record',4,provider=provider,model=model,retryReason='network',**fields)
        self.assertEqual(self.runs()[0]['agents'][1]['stage'],'retry')
        for seq in range(5,31):
            self.emit('tool',seq,name='read',phase='before',**fields)
        self.emit('record',31,provider=p,model=m,outcome='success',**fields)
        self.emit('finish',32,outcome='success',**fields)
        child = self.runs()[0]['agents'][1]
        self.assertEqual(child['status'],'success')
        self.assertEqual([(s['previous'],s['current'],s['reason']) for s in child['switches']],[(first,second,'network')])
        self.assertNotIn('retry',[s['stage'] for s in child['steps']])

    def test_resume_has_fresh_execution_and_old_events_cannot_retarget_it(self):
        old = self.launch()
        self.emit('start',1)
        self.emit('finish',2,state='completed')
        with patch.object(relay.subprocess,'call',return_value=0):
            relay.main('attach',dict(id=self.sid))
        self.assertNotEqual(old,self.launch(resume=True))
        with patch.object(relay.subprocess,'call',return_value=0):
            relay.main('attach',dict(id=self.sid))
        with self.assertRaises(ValueError):
            relay.main('event',dict(self.request,id=self.sid,parent=old,assignment=old,sequence=3,event='start'))
        self.assertEqual([r['id'] for r in self.runs()],[self.parent,old])
        self.assertEqual(self.runs()[1]['agents'][0]['status'],'reported')
        relay.main('clear',dict(id=self.sid))
        self.assertEqual(self.runs(),[])

    def test_shutdown_never_promotes_a_refusal_or_missing_delegation(self):
        for outcome,expected in [('refused','refused'),('failed','failed'),('success','unverified')]:
            self.launch()
            model = self.emit('start',1)['model']
            provider,model = model.split('/',1)
            self.emit('record',2,outcome=outcome,expectedChildren=2,provider=provider,model=model)
            self.emit('finish',3,outcome='success',state='completed')
            row = self.runs()[0]
            self.assertFalse(row['active'] or row['focusable'])
            self.assertEqual(row['agents'][0]['status'],expected)
            self.assertEqual(self.db.get(self.sid)['state'],'interrupted')

    def test_verified_pair_and_only_that_pair_can_report_success(self):
        self.launch()
        lead = self.emit('start',1)['model']
        child = self.emit('subagent',2,role='worker',agent='a'*64)['model']
        provider,model = child.split('/',1)
        for key in ('b'*64,'c'*64):
            fields = dict(role='worker',agent=key,provider=provider,model=model)
            self.emit('check',1,definition='a'*64,**fields)
            self.emit('record',2,outcome='success',**fields)
            self.emit('finish',3,outcome='success',**fields)
        provider,model = lead.split('/',1)
        self.emit('record',3,outcome='success',expectedChildren=2,provider=provider,model=model)
        self.emit('finish',4,outcome='success',expectedChildren=2)
        self.assertEqual([a['status'] for a in self.runs()[0]['agents']], ['success']*3)

    def test_disabled_timeline_preserves_checkpoint_without_assignments(self):
        request = dict(self.request,timeline=False)
        token = relay.main('plan',request)['token']
        with self.assertRaises(ValueError):
            relay.main('launch',dict(self.request,token=token))
        self.assertIsNone(relay.main('launch',dict(request,token=token))['execution'])
        self.assertTrue(self.db.sessions())
        self.assertEqual(self.runs(),[])

    def test_checkpoint_off_only_has_live_receipt(self):
        relay.main('save',dict(self.config,checkpoint=False))
        self.launch()
        self.assertEqual(self.runs()[0]['id'],self.parent)
        self.assertEqual(self.db.sessions(),[])
        with patch.object(relay.subprocess,'call',return_value=0) as omp:
            relay.main('attach',dict(id=self.sid))
        self.assertEqual(omp.call_args.kwargs['env']['MARU_RELAY_EXECUTION'],self.parent)
        self.assertEqual(self.runs(),[])

    def test_lock_loss_revocation_and_replaced_project_never_focus_or_report_completion(self):
        self.launch()
        self.emit('start',1)
        folder = relay.ROOT/self.sid
        path = folder/'scope.json'
        relay.store(path,dict(relay.read(path),tty='/dev/ttys009',owner=2345))
        with relay.lock(folder/'active'):
            self.assertTrue(self.runs()[0]['focusable'])
            with patch.object(relay_timeline.subprocess,'run') as process:
                process.return_value.returncode = 0
                process.return_value.stdout = 'ttys010\\n'
                with self.assertRaises(ValueError):
                    relay_timeline.focus(self.db,self.project,self.parent)
                self.assertEqual([c.args[0][0] for c in process.call_args_list],['/bin/ps'])
            with patch.object(relay.model_access,'checker',return_value=lambda _:False):
                self.assertFalse(self.runs()[0]['focusable'])
                with self.assertRaises(ValueError):
                    relay_timeline.focus(self.db,self.project,self.parent)
        self.assertEqual(self.runs()[0]['agents'][0]['status'],'disconnected')
        with patch.object(relay_timeline.subprocess,'run') as script, self.assertRaises(ValueError):
            relay_timeline.focus(self.db,self.project,self.parent)
        script.assert_not_called()
        root = Path(self.project)
        root.rename(root.with_name('moved'))
        root.mkdir()
        self.assertEqual(self.runs(),[])
