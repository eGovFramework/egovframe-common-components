import os
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import patch

import agent_board as board
import agent_watch as watch
import herdr_spaces as spaces
import workspace_map as mapping


class AgentSidebar(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.path = str(self.home/'api.sock')
        server = socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.addCleanup(server.close)
        server.bind(self.path)
        self.stamp = mapping.incarnation(self.path)
        self.pid = os.getppid()
        self.pane = 'w1:p2'
        self.agent = dict(pane_id=self.pane,agent='omp',agent_status='idle',terminal_id='t1',
                          workspace_id='w1',name='maru-'+'a'*24,interactive_ready=True)
        self.process = dict(pane_id=self.pane,foreground_process_group_id=self.pid,shell_pid=1)
        self.writes = []
        self.request = mapping._request
        for p in (patch.dict(os.environ,HERDR_ENV='1',HERDR_SOCKET_PATH=self.path,HERDR_PANE_ID=self.pane),
                  patch.object(board.w,'STATE',self.home/'state/packages'),
                  patch.object(spaces,'ROOT',self.home/'spaces'),
                  patch.object(mapping,'_request',side_effect=self.receive)):
            p.start()
            self.addCleanup(p.stop)

    def receive(self,path,stamp,method,params,timeout):
        self.assertEqual((path,stamp),(self.path,self.stamp))
        if method=='agent.get':
            self.assertEqual(params['target'],self.pane)
            return dict(agent=self.agent)
        self.assertEqual(params['pane_id'],self.pane)
        if method=='pane.process_info':
            return dict(process_info=self.process)
        self.assertIn(method,('pane.report_agent','pane.release_agent','pane.report_metadata'))
        self.writes.append((method,params))
        return {}

    def test_parent_and_background_worker_share_one_lifecycle(self):
        run = 'a'*32
        def emit(state,stage,child=False):
            event = dict(run=run,id='b'*32 if child else run,parent=run if child else '',kind='omp',
                         role='worker' if child else 'lead',state=state,stage=stage)
            board.record(str(self.home),self.pid,event,'observed')

        emit('running','work')
        self.assertEqual(self.writes[0][1]['state'],'working')
        emit('running','work',True)
        emit('waiting','wait')
        self.assertFalse(any(method=='pane.release_agent' for method,_ in self.writes))
        self.assertEqual(self.writes[-1][1]['display_agent'],'OMP · 하위 1')
        emit('blocked','ask',True)
        self.assertEqual(self.writes[-2][1]['state'],'blocked')
        self.assertEqual(self.writes[-1][1]['display_agent'],'OMP · 하위 1 · 확인 1')
        self.agent['agent_status'] = 'blocked'
        emit('running','work',True)
        self.assertEqual(self.writes[-2][1]['state'],'working')
        emit('done','finish',True)
        self.assertEqual(self.writes[-2][0],'pane.release_agent')
        self.assertTrue(self.writes[-1][1]['clear_display_agent'])
        self.assertIsNone(self.writes[-1][1]['tokens']['maru_children'])

    def test_parallel_claude_recovers_missing_counter_despite_late_sibling_ack(self):
        self.agent['agent'] = 'claude'
        run = 'a'*32
        def emit(name,stage='start',state='running'):
            event = dict(run=run,id=name*32,parent=run if name!='a' else '',kind='claude',
                         role='worker' if name!='a' else 'lead',state=state,stage=stage)
            board.record(str(self.home),self.pid,event,'observed')

        def interleave(path,stamp,method,params,timeout):
            if method=='pane.report_metadata':
                if params.get('display_agent')=='Claude · 하위 1':
                    emit('c')
                elif params.get('display_agent')=='Claude · 하위 2':
                    raise TimeoutError
            return self.receive(path,stamp,method,params,timeout)
        with patch.object(board.activity.time,'time',return_value=1800000000):
            emit('a')
            with patch.object(mapping,'_request',side_effect=interleave):
                emit('b')
            self.assertEqual(self.writes[-1][1]['display_agent'],'Claude · 하위 1')
            newer = self.writes[-2][1]['seq']
            self.assertGreater(newer,self.writes[-1][1]['seq'])
            emit('c','read')
            counter = self.writes[-1][1]
            self.assertEqual((counter['display_agent'],counter['tokens']['maru_children']),('Claude · 하위 2','2'))
            self.assertGreater(counter['seq'],newer)
            emit('b','read')
            self.assertIs(self.writes[-1][1],counter)
            emit('c','ask','blocked')
            emit('c')
            self.assertEqual(self.writes[-1][1]['display_agent'],'Claude · 하위 2 · 확인 1')
            emit('a','stop','done')
            self.assertTrue(self.writes[-1][1]['clear_display_agent'])

    def test_foreground_detection_can_catch_up_without_another_state_transition(self):
        run = 'a'*32
        lead = dict(run=run,id=run,parent='',kind='omp',role='lead',state='running',stage='work')
        child = dict(lead,id='b'*32,parent=run,role='worker',stage='start')
        with patch.dict(self.process,foreground_process_group_id=1):
            for event in (lead,child):
                board.record(str(self.home),self.pid,event,'observed')
        self.assertEqual(self.writes,[])
        board.record(str(self.home),self.pid,dict(child,stage='read'),'observed')
        self.assertEqual(self.writes[-1][1]['display_agent'],'OMP · 하위 1')

    def test_headless_claude_can_report_before_screen_detection_only_for_its_own_process(self):
        self.agent = None
        update = ('claude',2,0,5,False,'working')
        for pid,name in ((self.pid+1,'claude'),(self.pid,'zsh')):
            self.process['foreground_processes'] = [dict(pid=pid,name=name,argv=['claude'])]
            board._sidebar(self.pid,update)
        self.assertEqual(self.writes,[])
        self.process['foreground_processes'] = [dict(pid=self.pid,name='claude')]
        board._sidebar(self.pid,update)
        self.assertEqual(self.writes[0][1]['state'],'working')
        self.assertEqual(self.writes[1][1]['display_agent'],'Claude · 하위 2')

    def test_late_child_report_cannot_undo_shutdown(self):
        self.agent['agent'] = 'claude'
        def delayed(path,stamp,method,params,timeout):
            if method=='pane.report_agent':
                board._sidebar(self.pid,('claude',2,1,31,True,'blocked'))
            return self.receive(path,stamp,method,params,timeout)
        with patch.object(mapping,'_request',side_effect=delayed):
            board._sidebar(self.pid,('claude',2,1,30,False,'blocked'))
        # Herdr orders lifecycle and presentation independently by (pane,source,seq).
        release,clear,late,counter = self.writes
        self.assertEqual(release,('pane.release_agent',dict(pane_id=self.pane,agent='claude',
                                                           source='maru:activity',seq=31)))
        self.assertEqual(late,('pane.report_agent',dict(release[1],seq=30,state='blocked')))
        self.assertTrue(clear[1]['clear_display_agent'])
        self.assertEqual(counter[1]['tokens']['maru_children'],'2')
        for metadata,semantic in ((clear,release),(counter,late)):
            self.assertEqual(metadata[0],'pane.report_metadata')
            for key in ('source','seq','pane_id','agent'):
                self.assertEqual(metadata[1][key],semantic[1][key])

    def test_native_authority_retains_state_and_session_but_still_gets_counters(self):
        for owner in (dict(screen_detection_skipped=True),dict(agent_session=dict(source='herdr:omp'))):
            with self.subTest(owner=owner),patch.dict(self.agent,owner,agent_status='blocked'):
                self.writes.clear()
                board._sidebar(self.pid,('omp',2,0,5,False,'working'))
                (method,params), = self.writes
                self.assertEqual(method,'pane.report_metadata')
                self.assertEqual(params['display_agent'],'OMP · 하위 2')
                self.assertNotIn('state',params)

    def test_reassigned_pane_or_background_process_cannot_report_or_release(self):
        for fields in (dict(pane_id='w1:p3'),dict(foreground_process_group_id=self.pid+1),dict(shell_pid=self.pid)):
            with self.subTest(fields=fields),patch.dict(self.process,fields):
                for state in ('working','idle'):
                    board._sidebar(self.pid,('omp',0,0,2,False,state))
        with patch.dict(self.agent,agent='claude'):
            board._sidebar(self.pid,('omp',0,0,3,False,'blocked'))
        with patch.object(os,'getppid',side_effect=[self.pid,1]):
            board._sidebar(self.pid,('omp',0,0,4,False,'working'))
        self.assertEqual(self.writes,[])

    def test_server_replacement_after_foreground_check_receives_nothing(self):
        replacement = socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.addCleanup(replacement.close)
        def replace(path,stamp,method,params,timeout):
            if method=='pane.process_info':
                os.unlink(self.path)
                replacement.bind(self.path)
                replacement.listen()
                return dict(process_info=self.process)
            return self.request(path,stamp,method,params,timeout)
        with patch.object(mapping,'_request',side_effect=replace),self.assertRaisesRegex(ValueError,mapping.CHANGED):
            board._sidebar(self.pid,('omp',0,0,22,True,'idle'))
        replacement.setblocking(False)
        with self.assertRaises(BlockingIOError):
            replacement.accept()

    def test_empty_history_explains_h_hides_history_in_both_layouts(self):
        for width in (30,100):
            with self.subTest(width=width),patch.object(watch.curses,'curs_set',side_effect=watch.curses.error):
                scr = unittest.mock.Mock()
                scr.getmaxyx.return_value = (12,width)
                panel = watch.Board(scr,'project',None,None)
                panel.loaded = True
                for label in ('활성','이력 숨기기','활성'):
                    scr.addstr.reset_mock()
                    panel.draw(0)
                    body = next(call.args[2] for call in scr.addstr.call_args_list if call.args[0]==(1 if width==30 else 2))
                    self.assertIn(label,body)
                    if panel.hist:
                        self.assertNotIn('이력 보기',body)
                    panel.key(ord('h'))

    def test_relinquishing_busy_never_grants_mobile_prompt_authority(self):
        for seq,state in enumerate(('working','blocked','idle'),1):
            board._sidebar(self.pid,('omp',0,0,seq,False,state))
        self.assertEqual([params.get('state') for method,params in self.writes if method!='pane.report_metadata'],
                         ['working','blocked',None])
        row = dict(id='project',path=str(self.home),personalAllowed=True,space='w1')
        with patch.object(spaces,'_api',return_value=dict(agent=self.agent)),self.assertRaisesRegex(ValueError,spaces.DENIED):
            spaces._live(row,self.agent['name'])
