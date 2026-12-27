from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import socket
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

import herdr_spaces as h
import relay_usage


class HerdrSocket(unittest.TestCase):
    def test_agent_waiting_for_login_keeps_the_original_pane_without_retrying_start(self):
        waiting = h.subprocess.CompletedProcess([],1,'',json.dumps(dict(error=dict(code='agent_not_ready'))))
        agent = dict(name='test-agent',pane_id='w1:p1',terminal_id='test-terminal')
        retained = h.subprocess.CompletedProcess([],0,json.dumps(dict(result=dict(agent=agent))),'')
        with patch.object(h.subprocess,'run',side_effect=[waiting,retained]) as run:
            self.assertEqual(h._api('agent','start',agent['name'],'--kind','codex')['agent'],agent)
            self.assertEqual(run.call_args_list[-1].args[0][-3:],['agent','get',agent['name']])

    def test_snapshot_rpc_uses_bound_server_and_rejects_a_replacement(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as root, socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as server:
            path = str(Path(root)/'session.sock')
            server.bind(path)
            server.listen(1)
            server.settimeout(2)
            snapshot = dict(workspaces=[],agents=[],panes=[dict(cwd=root)])

            def serve():
                with server.accept()[0] as peer,peer.makefile('rb') as stream:
                    peer.settimeout(2)
                    request = json.loads(stream.readline())
                    response = dict(id=request['id'],result=dict(snapshot=snapshot))
                    peer.sendall(json.dumps(response).encode()+b'\n')
                    return request['method']

            with ThreadPoolExecutor(max_workers=1) as pool:
                received = pool.submit(serve)
                stamp,actual = h.mapping.inspect_session(path)
                self.assertEqual(received.result(),'session.snapshot')
                self.assertEqual(actual,snapshot)
            Path(path).unlink()
            with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as replacement:
                replacement.bind(path)
                replacement.listen(1)
                replacement.setblocking(False)
                with self.assertRaises(ValueError):
                    h.mapping.rpc(path,stamp,'workspace.focus',dict(workspace_id='reused'))
                with self.assertRaises(BlockingIOError):
                    replacement.accept()


class HerdrSpaces(unittest.TestCase):
    def test_personal_display_does_not_grant_mobile_access_in_a_work_folder(self):
        self.rows[1].update(group='personal',storageGroup='si')
        projects,_ = h._projects()
        with self.assertRaises(ValueError):
            h._project(projects,self.projects[1])
        self.assertEqual(h._project(projects,self.projects[0])['path'],str(self.folder))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir='/tmp')
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name).resolve()
        self.folder = home/'personal'/'앱 $(not-a-command)'
        other = home/'si'/self.folder.name
        self.tree = home/'elsewhere'/'worktree'
        self.rows = []
        for folder in (self.folder,other):
            folder.mkdir(parents=True)
            self.rows.append(dict(path=str(folder),name=folder.name,group=folder.parent.name,worktrees=[]))
        self.rows[0]['worktrees'].append(dict(path=str(self.tree),prunable=False))
        self.patch(patch.object(h.portfolio,'inventory',return_value=dict(projects=self.rows)))
        self.patch(patch.object(h.portfolio,'project_root',return_value=home))
        self.patch(patch.object(h,'ROOT',home/'receipts'))
        self.patch(patch.object(h.w,'STATE',home/'state/packages'))
        self.patch(patch.object(h.w,'HOME',home))
        self.patch(patch.object(h.relay.model_access,'PATH',home/'access.json'))
        self.patch(patch.object(h.relay,'personal'))
        self.server = socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.addCleanup(self.server.close)
        self.server.bind(str(home/'herdr.sock'))
        self.sessions = {h.SESSION:self.server.getsockname()}
        self.patch(patch.object(h,'_sessions',return_value=self.sessions))
        self.patch(patch.object(h,'_birth',return_value='launch'))
        self.requests = self.patch(patch.object(h.mapping,'rpc',side_effect=self.rpc))
        self.patch(patch.object(h.shutil,'which',return_value='/local/bin/codex'))
        self.run_cli = self.patch(patch.object(h,'_run',side_effect=self.cli))
        self.projects = list(h._projects()[0])
        self.snapshot = dict(workspaces=[dict(workspace_id='unrelated',label=self.folder.name)],
                             panes=[dict(workspace_id='unrelated',cwd=str(home),tab_id='unrelated')],agents=[])
        self.messages = []
        self.kind = 'codex'
        self.terminal = 'terminal-1'
        self.foreground = 23
        self.session_agents = []
        self.focused = None

    def patch(self, target):
        self.addCleanup(target.stop)
        return target.start()

    def rpc(self,path,stamp,method,params):
        if method=='session.snapshot':
            if path==self.server.getsockname():
                return dict(snapshot=self.snapshot)
            return dict(snapshot=dict(agents=self.session_agents,workspaces=[dict(workspace_id='w1')],
                                      panes=[dict(workspace_id='w1',cwd=str(self.folder))]))
        if method=='pane.process_info':
            return self.cli('--session',h.SESSION,'pane','process-info')['result']
        if method in ('agent.focus','workspace.focus'):
            self.focused = params.get('target') or params.get('workspace_id')
            return {}
        self.fail(method)

    def other_session(self):
        server = socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.addCleanup(server.close)
        server.bind(str(h.w.HOME/'other.sock'))
        self.sessions['other'] = server.getsockname()

    def cli(self,*args,**kwargs):
        self.assertEqual(args[0],'--session')
        action = args[2:4]
        self.assertEqual(args[1],h.SESSION)
        if action==('api','snapshot'):
            return dict(result=dict(snapshot=self.snapshot))
        if action==('workspace','create'):
            wid = 'w'+str(len(self.snapshot['workspaces']))
            workspace = dict(workspace_id=wid)
            self.snapshot['workspaces'].append(workspace)
            pane = dict(workspace_id=wid,cwd=args[args.index('--cwd')+1],terminal_id=self.terminal,pane_id='p',tab_id=wid+':t1')
            self.snapshot['panes'].append(pane)
            return dict(result=dict(workspace=workspace,root_pane=pane))
        if action==('tab','create'):
            wid = args[args.index('--workspace')+1]
            pane = dict(workspace_id=wid,cwd=args[args.index('--cwd')+1],terminal_id=self.terminal,
                        pane_id='p2',tab_id=wid+':t2')
            self.snapshot['panes'].append(pane)
            return dict(result=dict(root_pane=pane))
        if action==('pane','report-metadata'):
            key,value = args[-1].split('=')
            self.snapshot['panes'][-1]['tokens'] = {key:value}
            return ''
        if action in (('tab','focus'),('agent','focus')):
            self.focused = args[4]
            return dict(result={})
        if action==('workspace','report-metadata'):
            key,value = args[-1].split('=')
            self.snapshot['workspaces'][-1]['tokens'] = {key:value}
            return ''
        if action==('workspace','focus'):
            self.focused = args[4]
            return dict(result={})
        if action==('agent','start'):
            agent = dict(self.snapshot['panes'][-1],name=args[4],agent=args[6],agent_status='idle')
            self.snapshot['agents'].append(agent)
            return dict(result=dict(agent=agent))
        if action==('agent','get'):
            return dict(result=dict(agent=self.snapshot['agents'][0]))
        if action==('pane','process-info'):
            info = dict(shell_pid=12,foreground_process_group_id=self.foreground,
                        foreground_processes=[dict(name=self.kind,pid=self.foreground)])
            return dict(result=dict(process_info=info))
        if action==('agent','read'):
            return 'previous private transcript\n'+('> '+self.messages[0]+'\n답변' if self.messages else '')
        self.fail(action)

    def test_offline_inventory_is_complete_and_does_not_start_server(self):
        with patch.object(h,'_sessions',return_value={}), patch.object(h.subprocess,'Popen') as spawn:
            result = h.inventory()
            self.assertFalse(result['online'])
            self.assertEqual([r['path'] for r in result['projects']],[r['path'] for r in self.rows])
            spawn.assert_not_called()
        self.assertNotEqual(*self.projects)
        self.assertEqual(h.personal_path(self.projects[0]),str(self.folder))
        with self.assertRaises(ValueError):
            h.personal_path(self.projects[1])

    def test_open_then_sync_keeps_existing_workspaces_after_shell_changes_directory(self):
        row = h.open_shell(self.projects[0])['projects'][0]
        self.assertEqual(self.focused,row['space'])
        self.assertEqual(self.snapshot['panes'][1]['cwd'],str(self.folder))
        self.snapshot['panes'][1]['cwd'] = '/'
        first,second = h.sync(),h.sync()
        self.assertEqual(first['projects'],second['projects'])
        self.assertEqual([r['space'] for r in second['projects']],['w1','w2'])
        self.assertEqual([w['workspace_id'] for w in self.snapshot['workspaces']],['unrelated','w1','w2'])

    def test_managed_open_reuses_space_and_lists_non_chat_agents_without_granting_access(self):
        import spaces
        with patch.object(h.w,'launch_terminal') as launch:
            first = spaces.command(['open',self.projects[0],'terminal'])['projects'][0]
            self.assertFalse(self.snapshot['agents'])
            agent = dict(agent='codex',name='external',agent_status='working',terminal_id='t',
                         workspace_id=first['space'],cwd=str(self.folder))
            self.snapshot['agents'] = [agent,agent]
            second = spaces.command(['open',self.projects[0],'ghostty'])['projects'][0]
            launch.assert_called_with('herdr','ghostty',self.folder,'/local/bin/codex',spaces=True)
        self.assertEqual(first['space'],second['space'])
        self.assertEqual(len(self.snapshot['workspaces']),2)
        self.assertEqual(second['spaceAgents'],[dict(id='t',name='external',kind='codex',state='working')])
        self.assertEqual(second['agents'],[])
        self.assertEqual((second['running'],second['working']),(1,1))

    def test_open_omp_attaches_to_new_agent_on_running_server_without_a_prompt(self):
        import spaces
        from test_relay_policy import ASTRA
        local = h.w.HOME/'.local/bin/omp'
        local.parent.mkdir(parents=True)
        local.touch(mode=0o700)
        with patch.dict(h.os.environ,PATH='/usr/bin:/bin',PROVIDER_KEY='unrelated-provider-value'), \
                patch.dict(h.relay.TERMINALS,terminal=local):
            row = h.open_shell(self.projects[0])['projects'][0]
            self.kind = 'omp'
            self.terminal = 'terminal-2'
            args = ['start',row['id'],'omp',row['permission'],'on' if row['predictions'] else 'off','terminal']
            with patch.object(h,'_omp_model',return_value=(ASTRA,dict(composer=dict(predictions=row['predictions'])))), \
                    patch.object(h.w,'launch_terminal') as launch:
                result = spaces.command(args)
            launch.assert_called_once_with('herdr','terminal',self.folder,'/local/bin/codex',spaces=True)
        self.assertEqual(self.focused,result['projects'][0]['agents'][0]['id'])
        creates = [c.args for c in self.run_cli.call_args_list if c.args[3]=='create']
        self.assertEqual([c[2] for c in creates],['workspace','tab'])
        for call in creates:
            self.assertEqual(call[call.index('--env')+1],'PATH=/usr/bin:/bin:'+str(local.parent))
            self.assertNotIn('unrelated-provider-value',str(call))
        starts = [c.args for c in self.run_cli.call_args_list if c.args[2:4]==('agent','start')]
        self.assertEqual(len(starts),1)
        self.assertIn('--offline',starts[0])
        self.assertIn('--approval-mode',starts[0])
        self.assertEqual(starts[0][starts[0].index('--pane')+1],'p2')
        self.assertFalse(self.messages)

    def test_open_omp_rejects_stale_consent_nonpersonal_or_invalid_terminal_before_launch(self):
        import spaces
        row = h.inventory()['projects'][0]
        args = ['start',row['id'],'omp',row['permission'],'on' if row['predictions'] else 'off','terminal']
        with patch.object(h.w,'launch_terminal') as launch, \
                patch.dict(h.relay.TERMINALS,terminal=Path('/bin/sh'),ghostty=h.w.HOME/'missing'):
            for index,value in ((1,self.projects[1]),(3,'stale'),(4,'off' if row['predictions'] else 'on'),
                                (4,'maybe'),(5,'other'),(5,'ghostty'),(2,'sh')):
                changed = args.copy()
                changed[index] = value
                with self.subTest(index=index), self.assertRaises(ValueError):
                    spaces.command(changed)
            launch.assert_not_called()
        self.assertEqual(len(self.snapshot['workspaces']),1)

    def test_predictions_change_does_not_rewrite_open_herdr_sessions_or_permissions(self):
        import agent_hub, lab_inference
        from test_relay_policy import ASTRA, account
        snapshot = dict(at=0,accounts=[account('codex',ASTRA)])
        with patch.object(agent_hub,'projects',return_value=({str(self.folder):'project'},'')), \
                patch.object(h.relay,'settings',return_value=h.relay.policy.defaults()), \
                patch.object(relay_usage,'snapshot',return_value=snapshot),patch.object(lab_inference,'target'):
            key = h.permissions.command(['set','default','develop'])['projects'][0]['id']
            h.permissions.command(['set',key,'read'])
            paths = []
            for value in ('on','off','on'):
                h.permissions.command(['predictions',value])
                self.assertEqual(h.permissions.effective(self.folder),'read')
                self.assertEqual(h.permissions.load()['default'],'develop')
                with h._lock():
                    _,flags = h._arguments('omp','read',h.permissions.predictions_enabled())
                path = Path(flags[flags.index('--config')+1])
                paths.append(path)
                self.assertEqual(h.relay.read(path)['composer'],dict(predictions=value=='on',predictionAlternatives=value=='on'))
            self.assertFalse(h.relay.read(paths[1])['composer']['predictions'])
            with self.assertRaises(ValueError):
                h.permissions.command(['predictions','full'])

    def test_counts_each_terminal_once_per_server_including_worktrees(self):
        agent = dict(agent='codex',name='maru-'+'a'*24,agent_status='working',terminal_id='t',
                     workspace_id='w1',cwd=str(self.tree/'subdir'))
        self.snapshot['agents'] = [agent,agent]
        self.session_agents = [dict(agent,agent_status='idle',cwd=str(self.folder))]
        self.other_session()
        rows = h.inventory()['projects']
        self.assertEqual([(r['running'],r['working'],r['agents']) for r in rows],[(2,1,[]),(0,0,[])])

    def test_workspace_choices_use_exact_roots_and_never_enter_another_session(self):
        import spaces
        self.tree.mkdir(parents=True)
        self.other_session()
        first,second = self.projects
        for wid,path in (('w1',self.folder),('w2',self.tree),('ambiguous',self.folder),('token',self.folder)):
            self.snapshot['workspaces'].append(dict(workspace_id=wid,label=self.folder.name))
            self.snapshot['panes'].append(dict(workspace_id=wid,cwd=str(path),pane_id=wid,terminal_id='terminal-'+wid))
        self.snapshot['workspaces'][-1]['tokens'] = dict(maru_project=second)
        self.snapshot['panes'].append(dict(workspace_id='ambiguous',cwd=self.rows[1]['path']))
        result = spaces.command(['list'])
        rows = {s['workspace']:s for s in result['spaces'] if s['managed']}
        self.assertEqual({wid for wid,s in rows.items() if s['project']==first},{'w1','w2'})
        self.assertEqual(rows['w2']['registered'],[str(self.tree)])
        self.assertEqual(rows['unrelated']['project'],'')
        self.assertEqual(rows['ambiguous']['reason'],'충돌')
        self.assertEqual(rows['token']['reason'],'충돌')
        self.assertEqual(result['projects'][1]['space'],'')
        foreign, = [s for s in result['spaces'] if not s['managed']]
        self.assertNotEqual(foreign['id'],rows['w1']['id'])
        for action in ('focus','link','focus-agent'):
            with self.assertRaises(ValueError):
                spaces.command([action,first,foreign['id'],foreign['ticket']])
        chosen = rows['w2']
        spaces.command(['focus',first,chosen['id'],chosen['ticket']])
        self.assertEqual(self.focused,'w2')
        self.run_cli.assert_not_called()
        self.assertEqual([c.args[2] for c in self.requests.call_args_list if c.args[2]!='session.snapshot'],['workspace.focus'])

    def test_manual_mapping_is_local_and_must_be_reviewed_after_pane_move(self):
        row, = h.inventory()['spaces']
        project = self.projects[0]
        result = h.select('link',project,row['id'],row['ticket'])
        attached, = result['spaces']
        self.assertEqual(attached['project'],project)
        self.assertEqual(result['projects'][0]['space'],'')
        self.assertEqual(result['projects'][0]['agents'],[])
        self.assertEqual(h.inventory()['spaces'][0]['reason'],'수동')
        self.snapshot['panes'][0]['tab_id'] = 'moved'
        with self.assertRaises(ValueError):
            h.select('focus',project,row['id'],attached['ticket'])
        stale, = h.inventory()['spaces']
        self.assertEqual(stale['project'],'')
        self.assertEqual(stale['reason'],'재확인 필요')
        self.sessions.clear()
        offline, = h.inventory()['spaces']
        self.assertFalse(offline['managed'])
        self.assertEqual(h.select('unlink',project,offline['id'],offline['ticket'])['spaces'],[])
        self.assertIsNone(self.focused)
        self.run_cli.assert_not_called()

    def test_mobile_open_rechecks_original_generation_and_focuses_only_once(self):
        import mobile_resume as mobile, spaces
        project, name = self.launch()
        self.patch(patch.object(mobile,'_active_share',''))
        mobile.reset('share')
        mobile.pair('share','device','owner')
        spaces.command(['mobile','allow','device','status'])
        task, = mobile.targets(h.inventory())
        mobile.begin('share','device','first','resume',task)
        self.snapshot['agents'][0]['agent_status'] = 'working'
        result = spaces.command(['mobile','open','first'])
        self.assertEqual((self.focused,result['project'],result['agent']), (name,project,name))
        self.focused = None
        with self.assertRaises(ValueError):
            spaces.command(['mobile','open','first'])
        for mode in ('process','permission','project','session','revoke'):
            mobile.begin('share','device',mode,'resume',task)
            with self.subTest(mode=mode):
                if mode == 'process':
                    change = patch.object(h,'_birth',return_value='new')
                elif mode == 'permission':
                    change = patch.object(h.permissions,'effective',return_value='read')
                elif mode == 'project':
                    change = patch.dict(self.rows[0],storageGroup='si')
                elif mode == 'session':
                    change = patch.object(h.mapping,'incarnation',return_value='replaced')
                else:
                    spaces.command(['mobile','revoke','device'])
                    with self.assertRaises(ValueError):
                        spaces.command(['mobile','open',mode])
                    break
                with change, self.assertRaises(ValueError):
                    spaces.command(['mobile','open',mode])
        self.assertIsNone(self.focused)
        self.assertEqual(self.messages,[])

    def test_reused_workspace_and_terminal_ids_do_not_authorize_focus(self):
        project,name = self.launch()
        result = h.inventory()
        row, = [r for r in result['spaces'] if r['project']==project]
        agent, = row['agents']
        h.select('focus-agent',project,row['id'],agent['ticket'])
        self.assertEqual(self.focused,name)
        self.focused = None
        with patch.object(h,'_birth',return_value='different process'):
            with self.assertRaises(ValueError):
                h.select('focus-agent',project,row['id'],agent['ticket'])
        with patch.dict(self.snapshot['agents'][0],pane_id='moved'):
            with self.assertRaises(ValueError):
                h.select('focus-agent',project,row['id'],agent['ticket'])
        with patch.object(h.mapping,'incarnation',return_value='new session'):
            for action,ticket in [('focus',row['ticket']),('focus-agent',agent['ticket'])]:
                with self.assertRaises(ValueError):
                    h.select(action,project,row['id'],ticket)
        self.sessions.clear()
        with self.assertRaises(ValueError):
            h.select('focus',project,row['id'],row['ticket'])
        self.assertIsNone(self.focused)

    def test_partial_session_error_keeps_healthy_result_but_blocks_cleanup(self):
        self.sessions['offline'] = str(h.w.HOME/'gone.sock')
        result = h.inventory()
        self.assertTrue(result['online'])
        self.assertEqual(result['failed'],['offline'])
        with self.assertRaises(ValueError):
            h.live_snapshots()
        self.run_cli.assert_not_called()

    def test_native_sessions_do_not_silently_downgrade_project_permissions(self):
        for kind,label in [('copilot','GitHub Copilot'),('agy','Antigravity')]:
            with self.subTest(kind=kind):
                for mode in ('read','develop','full'):
                    with self.assertRaisesRegex(ValueError,'직접 승인'):
                        h._arguments(kind,mode,False)
                name,args=h._arguments(kind,'ask',False)
                self.assertEqual(name,label)
                self.assertEqual(h._kind({'agent':label}),kind)
                self.assertFalse({'--yolo','--allow-all','--auto-approve'}.intersection(args))

    def test_start_rejects_non_personal_or_non_agent_before_creating_workspace(self):
        for project,kind in ((self.projects[1],'codex'),(self.projects[0],'sh'),('unknown','omp')):
            with self.assertRaises(ValueError):
                h.start(project,kind)
        self.assertEqual(len(self.snapshot['workspaces']),1)

    def launch(self):
        result = h.start(self.projects[0],'codex')
        return self.projects[0],result['projects'][0]['agents'][0]['id']

    def test_desktop_launch_requires_current_consent_in_both_directions(self):
        import agent_hub, spaces
        row = h.inventory()['projects'][0]
        args = ['start',row['id'],'omp',row['permission']]
        with patch.object(agent_hub,'projects',return_value=({},'')):
            for new,old in [('on','off'),('off','on')]:
                h.permissions.command(['predictions',new])
                with self.assertRaisesRegex(ValueError,'추천 설정'):
                    spaces.command([*args,old])
            with self.assertRaises(ValueError):
                spaces.command(args)
        self.assertEqual(len(self.snapshot['workspaces']),1)
        result = spaces.command(['start',row['id'],'codex',row['permission'],'off'])
        self.assertEqual(result['projects'][0]['agents'][0]['kind'],'codex')

    def test_desktop_launch_accepts_decomposed_permission_but_not_a_different_mode(self):
        import spaces
        row = h.inventory()['projects'][0]
        args = ['start',row['id'],'codex']
        with self.assertRaisesRegex(ValueError,'세션 권한'):
            spaces.command([*args,unicodedata.normalize('NFD','전체 허용'),'off'])
        self.assertFalse(self.snapshot['agents'])
        result = spaces.command([*args,unicodedata.normalize('NFD',row['permission']),'off'])
        self.assertEqual(result['projects'][0]['agents'][0]['kind'],'codex')

    def test_consent_changed_during_workspace_creation_stops_dispatch(self):
        import agent_hub
        create = h._create
        def change(row):
            pane = create(row)
            h.permissions.command(['predictions','on'])
            return pane
        with patch.object(agent_hub,'projects',return_value=({},'')), patch.object(h,'_create',change):
            with self.assertRaisesRegex(ValueError,'추천 설정'):
                h.start(self.projects[0],'codex','직접 승인',False)
        self.assertFalse(self.snapshot['agents'])

    def test_changed_permission_rejects_old_start_and_old_prompt(self):
        import agent_hub
        with patch.object(agent_hub,'projects',return_value=({str(self.folder):'project'},'')):
            cfg=h.permissions.command(['set','default','full'])
            with self.assertRaises(ValueError):
                h.start(self.projects[0],'codex','직접 승인',False)
            project,name=self.launch()
            key=cfg['projects'][0]['id']
            h.permissions.command(['set',key,'read'])
            row = h.inventory()['projects'][0]
            self.assertEqual(row['agents'],[])
            self.assertEqual(len(row['spaceAgents']),1)
            with self.assertRaises(ValueError):
                h.prompt(project,name,'기존 권한으로 보내지 않기')
            self.assertEqual(self.messages,[])
            self.assertEqual(h.permissions.effective(self.folder),'read')
            h.permissions.command(['set',key,'inherit'])
            self.assertEqual(h.permissions.effective(self.folder),'full')
            self.assertEqual(h.inventory()['projects'][0]['agents'][0]['id'],name)

    def test_unknown_launch_permission_keeps_desktop_session_but_blocks_mobile(self):
        project,name = self.launch()
        path = h.ROOT/(name+'.json')
        record = h.relay.read(path)
        del record['mode']
        h.relay.store(path,record)
        row = h.inventory()['projects'][0]
        self.assertEqual(row['agents'],[])
        self.assertEqual(row['spaceAgents'][0]['id'],self.terminal)
        with self.assertRaisesRegex(ValueError,'세션 권한'):
            h.prompt(project,name,'상태 요약')
        self.assertFalse(self.messages)
        self.assertEqual(h.relay.read(path),record)

    def dispatch_target(self,kind):
        self.kind = kind
        self.patch(patch.object(h,'_channel',return_value=h.ROOT/'reply'))
        args = ['--model','openai-codex/gpt-6.3-astra'] if kind=='omp' else []
        with patch.object(h,'_arguments',return_value=(kind,args)):
            result = h.start(self.projects[0],kind)
        name = result['projects'][0]['agents'][0]['id']
        h.space_memory.status(self.folder,'enable')
        listener = self.server
        listener.listen(1)
        listener.settimeout(2)
        return self.projects[0],name,listener

    def refused_write(self,kind):
        project,name,listener = self.dispatch_target(kind)
        with h.permissions.preference_lock():
            h.relay.store(h.permissions._path(),dict(default='ask',projects={},predictions=True))
        token = h.space_memory.begin(self.folder,name,'첫 질문')
        h.space_memory.complete(self.folder,name,token,dict(text='오류',state='idle'))
        offer = h.space_memory.status(self.folder)['items'][0]['text']
        file,_ = h.space_memory._location(self.folder)
        previous = file.read_bytes()

        def revoke():
            # Change the real isolated policy after initial authorization but before connect.
            with h.permissions.preference_lock():
                h.relay.store(h.permissions._path(),dict(default='read',projects={},predictions=True))
            return {h.SESSION:listener.getsockname()}

        for text in (offer,'비밀번호를 확인해줘'):
            with h.permissions.preference_lock():
                h.relay.store(h.permissions._path(),dict(default='ask',projects={},predictions=True))
            with patch.object(h,'_sessions',side_effect=revoke), \
                    self.assertRaisesRegex(h.PromptError,'전송하지 않았습니다.*세션 권한') as failure:
                h.prompt(project,name,text)
            self.assertEqual(failure.exception.delivery,'not_sent')
            with listener.accept()[0] as peer:
                self.assertEqual(peer.recv(1),b'')
            self.assertEqual(file.read_bytes(),previous)

    def test_mobile_lease_revoked_immediately_before_socket_write(self):
        project,name,listener = self.dispatch_target('codex')
        def revoked(state):
            raise ValueError('회수됨')
        with self.assertRaises(h.PromptError) as failure:
            h.prompt(project,name,'전송 직전 회수',check=revoked)
        self.assertEqual(failure.exception.delivery,'not_sent')
        with listener.accept()[0] as peer:
            self.assertEqual(peer.recv(1),b'')

    def test_permission_change_before_socket_write_sends_nothing(self):
        self.refused_write('codex')

    def test_omp_revocation_blocks_mobile_prompt_on_existing_session(self):
        project,name,_ = self.dispatch_target('omp')
        model = h.relay.read(h.ROOT/(name+'.json'))['model']
        h.relay.store(h.relay.model_access.PATH,dict(version=1,rules={
            model:dict(publicOnly=False,areas=['sprint'])}))
        with self.assertRaisesRegex(h.PromptError,'협업 권한') as failure:
            h.prompt(project,name,'프로젝트를 검토해줘')
        self.assertEqual(failure.exception.delivery,'not_sent')

    def test_omp_permission_change_preserves_previous_offer_and_history(self):
        self.refused_write('omp')

    def lost_response(self,kind):
        project,name,listener = self.dispatch_target(kind)

        def receive():
            with listener.accept()[0] as peer,peer.makefile('rb') as stream:
                peer.settimeout(2)
                request = json.loads(stream.readline())
                peer.sendall(b'invalid reply\n')
                return request

        with ThreadPoolExecutor(max_workers=1) as pool, \
                patch.object(h,'_sessions',return_value={h.SESSION:listener.getsockname()}):
            received = pool.submit(receive)
            with self.assertRaisesRegex(h.PromptError,'중복 전송하지 말고') as failure:
                h.prompt(project,name,'결과를 확인해줘')
            self.assertEqual(failure.exception.delivery,'uncertain')
            self.assertEqual(received.result()['params']['text'],'결과를 확인해줘')
        listener.setblocking(False)
        with self.assertRaises(BlockingIOError):
            listener.accept()
        item, = h.space_memory.status(self.folder)['items']
        self.assertEqual((item['state'],item['text']),('pending','결과를 확인해줘'))

    def test_lost_response_keeps_single_pending_submission(self):
        self.lost_response('codex')

    def test_omp_lost_response_keeps_single_pending_submission(self):
        self.lost_response('omp')

    def test_only_new_answer_and_one_submission(self):
        project,name = self.launch()
        with patch.object(h._Dispatch,'submit',side_effect=lambda row,name,text:self.messages.append(text)):
            result = h.prompt(project,name,'변경점을\n설명해 줘')
        self.assertEqual(result,dict(text='답변',state='idle'))
        self.assertEqual(self.messages,['변경점을 설명해 줘'])

    def test_never_prompt_suspended_replaced_or_blocked_agent(self):
        project,name = self.launch()
        agent = self.snapshot['agents'][0]
        for fields in (dict(agent_status='blocked'),dict(agent_status='working'),dict(agent_status='unknown'),
                       dict(terminal_id='other'),dict(foreground_cwd='/'),dict(name='another'),
                       dict(agent='claude'),dict(interactive_ready=False),dict(workspace_id='other')):
            with self.subTest(fields=fields),patch.dict(agent,fields),self.assertRaises(ValueError):
                h.prompt(project,name,'진행 상황 알려줘')
        for self.foreground in (12,24):
            self.assertEqual(h.inventory()['projects'][0]['agents'],[])
            with self.assertRaises(ValueError):
                h.prompt(project,name,'진행 상황 알려줘')
        self.assertEqual(self.messages,[])

    def test_recreated_project_cannot_claim_old_terminal(self):
        project,name = self.launch()
        self.folder.rename(self.folder.with_name('archived'))
        self.folder.mkdir()
        self.assertEqual(h.inventory()['projects'][0]['agents'],[])
        with self.assertRaises(ValueError):
            h.prompt(project,name,'개요')
        self.assertEqual(self.messages,[])

    def test_no_commands_controls_or_approvals(self):
        project,name = self.launch()
        for text in ('/model',' \n!sh','--session','yes','승인','1','a\x1b[201~','a\rb','x'*4001):
            with self.subTest(text=text[:10]),self.assertRaises(ValueError):
                h.prompt(project,name,text)
        self.assertEqual(self.messages,[])

    def test_manual_collaboration_does_not_authorize_automatic_herdr_model_selection(self):
        cfg = dict(h.relay.policy.defaults(),enabled=True,mode='manual')
        with patch.object(h.relay,'settings',return_value=cfg), patch.object(h.relay,'Journal') as journal, \
                self.assertRaisesRegex(ValueError,'수동 지정'):
            h.start(self.projects[0],'omp')
        journal.assert_not_called()
        self.run_cli.assert_not_called()

    def test_agent_board_moves_only_the_managed_pane_without_chat_or_new_windows(self):
        import agent_panes
        _,name = self.launch()
        project = str(self.folder)
        self.snapshot['agents'].append(dict(self.snapshot['agents'][0],name='external',terminal_id='other',
                                            pane_id='external-pane'))
        rows,issues = agent_panes.observe(project)
        self.assertEqual((len(rows),issues),(2,[]))
        managed, = [r for r in rows if r['focusable']]
        unmanaged, = [r for r in rows if not r['focusable']]
        workspaces,commands = len(self.snapshot['workspaces']),len(self.run_cli.call_args_list)
        self.assertIsNone(self.focused)
        for stale in (unmanaged['id'],'f'*64,'not-an-id'):
            with self.subTest(id=stale[:8]),self.assertRaises(ValueError):
                agent_panes.focus(project,stale)
        self.assertIsNone(self.focused)
        self.assertEqual(agent_panes.focus(project,managed['id']),dict(ok=True))
        self.assertEqual(self.focused,name)
        methods = [c.args[2] for c in self.requests.call_args_list]
        self.assertEqual(methods.count('agent.focus'),1)
        self.assertEqual((len(self.snapshot['workspaces']),len(self.run_cli.call_args_list)),(workspaces,commands))
        self.assertEqual(self.messages,[])

    def test_old_agent_label_on_foreground_shell_is_not_a_new_waiting_worker(self):
        import agent_panes
        self.launch()
        project = str(self.folder)
        agent = self.snapshot['agents'][0]
        agent.update(agent='claude',name='external')
        self.foreground = 12  # shell_pid, even though Herdr still reports idle
        self.assertEqual(agent_panes.observe(project),([],[]))
        row = h.inventory()['projects'][0]
        self.assertEqual((row['running'],row['spaceAgents']),(0,[]))
        agent['launch_pending'] = True
        pending, = agent_panes.observe(project)[0]
        self.assertFalse(pending['focusable'])
        self.assertEqual(pending['kind'],'claude')

    def test_expanded_inventory_uses_one_foreground_observation_even_if_agent_exits_mid_read(self):
        import spaces
        self.launch()
        self.kind = 'claude'
        self.snapshot['agents'][0].update(agent='claude',name='external')
        # The agent exits immediately after the first process-info response.
        def exit_after_probe(*args):
            result = self.rpc(*args)
            if args[2]=='pane.process_info':
                self.foreground = 12
            return result
        self.requests.side_effect = exit_after_probe
        selected, other = spaces.command(['list', self.projects[0]])['projects']
        self.assertNotIn('board', other)
        worker, = selected['board']['rows']
        self.assertEqual((selected['running'], worker['active'], worker['focusable']), (1, True, False))
        # Herdr's last label can outlive its foreground process.
        for state in ('idle','working','blocked'):
            self.snapshot['agents'][0]['agent_status'] = state
            result = spaces.command(['list', self.projects[0]])
            selected = result['projects'][0]
            self.assertEqual((selected['running'], selected['working'], selected['board']['rows']), (0,0,[]))
            self.assertFalse(any(s['agents'] for s in result['spaces']))
        self.assertNotIn('board', spaces.command(['list'])['projects'][0])

    def test_expanded_inventory_preserves_healthy_activity_when_another_session_disappears(self):
        import spaces
        self.launch()
        self.sessions['unreachable'] = str(self.folder/'missing.sock')
        result = spaces.command(['list', self.projects[0]])
        selected = result['projects'][0]
        self.assertEqual(result['failed'], ['unreachable'])
        self.assertEqual(selected['running'], 1)
        self.assertTrue(selected['board']['issues'])
        worker, = selected['board']['rows']
        self.assertTrue(worker['active'] and worker['focusable'])
        self.assertEqual(worker['terminal'], self.terminal)
        self.assertIsNone(self.focused)

    def test_expanded_inventory_does_not_substitute_a_project_after_removal(self):
        import spaces
        self.rows.pop(0)
        remaining, = spaces.command(['list', self.projects[0]])['projects']
        self.assertEqual(remaining['id'], self.projects[1])
        self.assertNotIn('board', remaining)

    def test_agent_board_id_from_another_generation_never_focuses(self):
        import agent_panes
        self.launch()
        project = str(self.folder)
        old, = [r['id'] for r in agent_panes.observe(project)[0] if r['focusable']]
        changes = dict(process=patch.object(h,'_birth',return_value='new'),
                       session=patch.object(h.mapping,'incarnation',return_value='replaced'),
                       pid=patch.object(self,'foreground',24))
        for mode,change in changes.items():
            with self.subTest(mode=mode),change:
                rows = agent_panes.observe(project)[0]
                self.assertFalse([r for r in rows if r['focusable'] or r['id']==old])
                with self.assertRaises(ValueError):
                    agent_panes.focus(project,old)
        self.assertIsNone(self.focused)
        self.assertEqual(agent_panes.focus(project,old),dict(ok=True))  # unchanged generation still works

    def test_agent_board_managed_name_in_another_session_is_observed_but_not_movable(self):
        import agent_panes
        _,name = self.launch()
        project = str(self.folder)
        self.other_session()
        self.session_agents = [dict(self.snapshot['agents'][0])]
        rows = agent_panes.observe(project)[0]
        self.assertEqual(len(rows),2)
        foreign, = [r for r in rows if not r['focusable']]
        managed, = [r for r in rows if r['focusable']]
        self.assertNotEqual(foreign['id'],managed['id'])
        with self.assertRaises(ValueError):
            agent_panes.focus(project,foreign['id'])
        self.assertIsNone(self.focused)
        agent_panes.focus(project,managed['id'])
        self.assertEqual(self.focused,name)
        paths = {c.args[0] for c in self.requests.call_args_list if c.args[2]=='agent.focus'}
        self.assertEqual(paths,{self.server.getsockname()})

    def test_unmanaged_omp_rejects_contributor_and_metered_models(self):
        account = dict(id='codex',models=['openai-codex/gpt-5-contributor','openai/gpt-5'],
                       ready=True,remaining=90,reset=None)
        with patch.object(h.relay,'settings',return_value=h.relay.policy.defaults()), \
                patch.object(relay_usage,'snapshot',return_value=dict(at=0,accounts=[account])), \
                self.assertRaises(ValueError):
            h.start(self.projects[0],'omp')
        self.assertEqual(len(self.snapshot['workspaces']),1)
