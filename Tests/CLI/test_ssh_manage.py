import io, unittest, tempfile, subprocess, json
from pathlib import Path
from unittest.mock import patch
import ssh_manage as s


class AuditHistory(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        state=patch.object(s,'STATE',Path(tmp.name)/'access')
        state.start()
        self.addCleanup(state.stop)
        self.path=s.STATE/'events.jsonl'

    def record(self,fp):
        row=['2026-02-01T02:03:04','create',fp,'ok','local']
        return json.dumps(row,ensure_ascii=False).encode()+b'\n'

    def test_latest_ten_before_and_after_large_history_and_append(self):
        self.assertEqual(s.recent_events(),[])
        self.assertFalse(s.STATE.exists())
        s.STATE.mkdir()
        tail=b''.join(self.record(str(n)) for n in range(12))
        expected=[str(n) for n in reversed(range(2,12))]
        for prefix in (b'',self.record('older')*5000):
            self.path.write_bytes(prefix+tail)
            self.assertEqual([r.split('\n')[-1] for r in s.recent_events()],expected)
        self.assertGreater(self.path.stat().st_size,262196)
        s.audit('unload','latest','failed','local')
        rows=s.recent_events()
        self.assertEqual([r.split('\n')[-1] for r in rows],['latest']+expected[:-1])
        self.assertTrue(rows[0].endswith('에이전트 해제 · 실패\nlatest'))

    def test_boundary_spanning_oversized_and_partial_entries_stay_separate(self):
        s.audit('create','before','ok','local')
        long_fp='지문'*12000
        with self.path.open('ab') as out:
            out.write(b'X'*300000+self.record('fake suffix'))
            out.write(self.record(long_fp))
            out.write(b'["unfinished"')
        s.audit('unload','after','ok','local')
        rows=s.recent_events()
        self.assertEqual([r.split('\n')[-1] for r in rows],
                         ['after','기록 형식을 확인하세요.',long_fp,'기록 형식을 확인하세요.','before'])

    def test_linked_or_writable_history_is_not_read_or_modified(self):
        s.audit('create','private','ok','local')
        self.assertEqual(self.path.stat().st_mode & 0o077,0)
        original=self.path.rename(s.STATE/'original')
        data=original.read_bytes()
        for kind in ('symlink','hardlink','writable'):
            with self.subTest(kind=kind):
                if kind=='symlink':
                    self.path.symlink_to(original)
                elif kind=='hardlink':
                    s.os.link(original,self.path)
                else:
                    self.path.write_bytes(data)
                    self.path.chmod(0o666)
                self.assertEqual(s.recent_events(),[])
                with self.assertRaises(ValueError):
                    s.audit('create','unexpected','ok','local')
                self.assertEqual(self.path.read_bytes(),data)
                self.path.unlink()


class Keys(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home=Path(tmp.name).resolve()
        for attr,value in [('SSH',self.home/'.ssh'),('STATE',self.home/'state')]:
            p=patch.object(s,attr,value)
            p.start()
            self.addCleanup(p.stop)
        for obj,attr,value in [(s.w,'STATE',self.home/'lock'),(s.git_accounts,'STORE',self.home/'git-hosts.json')]:
            p=patch.object(obj,attr,value)
            p.start()
            self.addCleanup(p.stop)
        s.SSH.mkdir(mode=0o700)
        for name in ('existing','new'):
            subprocess.run(['/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-f',s.SSH/name],check=True)

    def test_bad_log_entries_leave_adjacent_audit_records_readable(self):
        s.audit("create","before","ok","local")
        with (s.STATE/"events.jsonl").open("ab") as out:
            for line in (b"["*1500+b"]"*1500,b'"abcde"',b'{"a":0,"b":0,"c":0,"d":0,"e":0}',
                         b'["2026-02-01T02:03:04","create","\\ud800","ok","local"]',
                         b'["2026-02-01T02:03:04","create","\xff","ok","local"]'):
                out.write(line+b"\n")
        s.audit("unload","after","failed","local")
        rows=s.recent_events()
        self.assertTrue(rows[0].endswith("에이전트 해제 · 실패\nafter"))
        self.assertEqual(rows[1:-1],["기록 형식을 확인하세요."]*5)
        self.assertTrue(rows[-1].endswith("키 생성 · 완료\nbefore"))

    def test_invalid_plan_requests(self):
        for body,hint in [('{}','action'),('[]','JSON 객체'),('{"action":','JSON 객체'),
                          ('{"action":"bind"}','키 이름'),('{"action":"bind","name":"existing"}','지문')]:
            with self.subTest(body=body),patch.object(s.sys,'stdin',io.StringIO(body)):
                with self.assertRaisesRegex(ValueError,hint):
                    s.main(['plan'])

    def test_invalid_read_and_open_requests(self):
        for command,body,hint in [('open','[]','JSON 객체'),('open','{"action":','JSON 객체'),
                                  ('open','{}','action'),('read','{"action":"copy"}','키 이름'),
                                  ('read','{"action":"copy","name":"new"}','지문'),
                                  ('read','{"action":"copy","name":[],"fp":"bad"}','키 이름'),
                                  ('read','{"action":"git-list"}','호스트'),
                                  ('read','{"action":"git-list","host":[]}','호스트'),
                                  ('read','{"action":"git-test"}','호스트')]:
            with self.subTest(body=body),patch.object(s.sys,'stdin',io.StringIO(body)), \
                 patch.object(s,'run') as run,patch.object(s.git_accounts,'token') as token:
                with self.assertRaisesRegex(ValueError,hint):
                    s.main([command])
                run.assert_not_called()
                token.assert_not_called()
                self.assertFalse((s.STATE/'session.json').exists())

    def test_copy_verifies_public_key_without_requiring_private_file(self):
        fp,key=s.public('existing')
        (s.SSH/'existing').unlink()
        request=dict(action='copy',name='existing',fp=fp)
        with patch.object(s.sys,'stdin',io.StringIO(json.dumps(request))):
            self.assertEqual(s.main(['read'])['message'],key)
        with patch.object(s.sys,'stdin',io.StringIO(json.dumps(dict(request,fp='changed')))):
            with self.assertRaisesRegex(ValueError,'지문'):
                s.main(['read'])

    def test_local(self):
        (s.SSH/'link.pub').symlink_to(s.SSH/'existing.pub')
        with patch.object(s,'agent',return_value=set()):
            rows=s.local()
            self.assertEqual([r['name'] for r in rows],['existing','new'])
            self.assertTrue(all(r['pair'] for r in rows))
        with self.assertRaises(ValueError):
            s.filename('../new')
        with self.assertRaises(ValueError):
            s.create('existing')

    def test_changed(self):
        proof=s.public('existing')[0]
        (s.SSH/'existing.pub').write_bytes((s.SSH/'new.pub').read_bytes())
        with self.assertRaises(ValueError):
            s.identity({'name':'existing','fp':proof})

    def test_create_requires_passphrase(self):
        def generate(args,check):
            # Simulate submitting a blank passphrase in Terminal.
            path=args[args.index('-f')+1]
            path.write_bytes((s.SSH/'new').read_bytes())
            Path(str(path)+'.pub').write_bytes((s.SSH/'new.pub').read_bytes())
        with patch.object(s.sys.stdin,'isatty',return_value=True),patch.object(s.subprocess,'run',side_effect=generate):
            with self.assertRaisesRegex(ValueError,'암호'):
                s.create('maru_gitlab')
        self.assertFalse((s.SSH/'maru_gitlab').exists())
        self.assertFalse((s.SSH/'maru_gitlab.pub').exists())
        with self.assertRaises(ValueError):
            s.launch_session(dict(action='create',name='../config'))

    def test_git_rotation(self):
        host='team.example.org'
        s.git_accounts.STORE.write_text(json.dumps([host]))
        fp,key=s.public('new')
        old,previous=s.public('existing')
        records=[dict(id=8,key=previous,title='other Mac',usage_type='auth_and_signing')]
        writes=[]
        def request(h,secret,route,method='GET',body=None):
            self.assertEqual(h,host)
            self.assertEqual(secret,'ticket')
            if route=='user':
                return dict(id=17,username='dev')
            if method=='GET':
                return list(records)
            writes.append((route,method))
            if method=='POST':
                self.assertEqual(body,dict(key=key,title='MARU new',usage_type='auth'))
                records.append(dict(id=9,**body))
            else:
                records.pop(0)

        def call(command,**req):
            with patch.object(s.sys,'stdin',io.StringIO(json.dumps(req))):
                return s.main([command])

        req=dict(name='new',fp=fp,host=host,target=old,account='dev')
        with patch.object(s.git_accounts,'token',return_value='ticket'),patch.object(s.git_accounts,'request',side_effect=request),patch.object(s,'git_test') as test,patch.object(s,'check_default'):
            snapshot=call('read',action='git-list',host=host)
            self.assertEqual(snapshot['entries'][0]['title'],'other Mac')
            self.assertEqual(snapshot['keys'],[old])
            req.update(action='git-add',version=snapshot['version'])
            plan=call('plan',**req)
            self.assertFalse(writes)
            with self.assertRaises(ValueError):
                call('apply',token='stale',**req)
            self.assertFalse(writes)
            snapshot=call('apply',token=plan['token'],**req)
            req.update(action='git-revoke',version=snapshot['version'])
            with self.assertRaisesRegex(ValueError,'기본 키'):
                call('plan',**req)
            req.update(action='git-bind')
            snapshot=call('apply',token=call('plan',**req)['token'],**req)
            self.assertEqual(snapshot['bound'],'new')
            req.update(action='git-revoke',version=snapshot['version'])
            plan=call('plan',**req)
            self.assertIn('서명',plan['message'])
            test.side_effect=ValueError('인증 실패')
            with self.assertRaisesRegex(ValueError,'인증 실패'):
                call('apply',token=plan['token'],**req)
            self.assertEqual(writes,[('user/keys','POST')])
            test.side_effect=None
            snapshot=call('apply',token=plan['token'],**req)
            self.assertEqual(writes[-1],('user/keys/8','DELETE'))
            self.assertEqual(snapshot['keys'],[fp])
            self.assertTrue((s.SSH/'existing').is_file())
            events=(s.STATE/'events.jsonl').read_text()
            self.assertNotIn('ticket',events)
            self.assertNotIn(host,events)
            self.assertIn('failed',events)
            req.update(version=snapshot['version'],target=fp)
            with self.assertRaisesRegex(ValueError,'마지막'):
                call('plan',**req)
            records.append(dict(id=10,key=previous,title='signing',usage_type='signing'))
            self.assertEqual(s.git_inventory(host)['keys'],[fp])
            with self.assertRaisesRegex(ValueError,'변경'):
                call('plan',**req)
            with self.assertRaises(ValueError):
                s.git_inventory('unregistered.example.org')

    def test_git_greeting(self):
        path=s.SSH/'new'
        fp=s.public('new')[0]
        with patch.object(s,'agent',return_value={fp}),patch.object(s,'run') as run:
            run.return_value=subprocess.CompletedProcess([],1,'',"Hi dev! You've successfully authenticated, but GitHub does not provide shell access.")
            s.git_test(path,'github.com','dev',fp)
            self.assertIn(str(path)+'.pub',run.call_args.args)
            with self.assertRaises(ValueError):
                s.git_test(path,'github.com','other',fp)
            run.return_value=subprocess.CompletedProcess([],0,'Welcome to GitLab, @dev!\n','')
            s.git_test(path,'team.example.org','dev',fp)
            with self.assertRaises(ValueError):
                s.git_test(path,'team.example.org','other',fp)

    def test_github_config_preserved(self):
        host='github.com'
        config=s.SSH/'config'
        config.write_text('Host *\n    ServerAliveInterval 20\n')
        file=s.git_config(host)[0]
        file.parent.mkdir()
        original=s.git_text(host,'existing')
        file.write_text(original)
        with patch.object(s,'check_default',side_effect=ValueError):
            with self.assertRaises(ValueError):
                s.git_binding(host,s.SSH/'new',True)
        self.assertEqual(file.read_text(),original)
        self.assertEqual(config.read_text(),'Host *\n    ServerAliveInterval 20\n')
        file.write_text(original+'# manual\n')
        with self.assertRaises(ValueError):
            s.git_binding(host,None,True)
        self.assertEqual(file.read_text(),original+'# manual\n')

    def test_preserve_custom_alias(self):
        req=dict(node='peer',ip='100.100.1.2',user='dev',name='new',fp=s.public('new')[0])
        with patch.object(s,'destination',return_value=['-p','22','dev@100.100.1.2']):
            text=s.alias_op('bind',req,False).split('\n',1)[1]
            path=s.SSH/'maru.d/maru-100-100-1-2.conf'
            path.parent.mkdir()
            path.write_text(text+'    ServerAliveInterval 20\n')
            with self.assertRaisesRegex(ValueError,'직접 수정'):
                s.alias_op('unbind',req,True)
            self.assertIn('ServerAliveInterval',path.read_text())
            path.write_text(text)
            s.alias_op('unbind',req,True)
            self.assertFalse(path.exists())

    def test_existing_server_rotation(self):
        import authorized_edit as ae
        root=self.home/'remote'
        root.mkdir(mode=0o700)
        fp,old=s.public('existing')
        other,key=s.public('new')
        path=root/'authorized_keys'
        original=b'# keep\ncommand="echo hello world" '+old.encode()+b' owner\n'
        path.write_bytes(original)
        state=ae.edit(root,dict(op='list'))
        self.assertEqual(state['keys'],[fp])
        with self.assertRaises(ValueError):
            ae.edit(root,dict(op='remove',target=fp,keep=other,version=state['version']))
        result=ae.edit(root,dict(op='add',key=key,target=other,version=state['version']))
        self.assertTrue(path.read_bytes().startswith(original))
        with self.assertRaises(ValueError):
            ae.edit(root,dict(op='remove',target=fp,keep=other,version=state['version']))
        ae.edit(root,dict(op='remove',target=fp,keep=other,version=result['version']))
        self.assertEqual(path.read_bytes(),b'# keep\n'+key.encode()+b' MARU\n')

    def test_rollback(self):
        old=s.public('existing')[0]
        fp=s.public('new')[0]
        req=dict(name='existing',fp=old,new='new',target=fp,version='v1')
        with patch.object(s,'remote',side_effect=[dict(version='v1',keys=[old]),dict(version='v2'),ValueError(),{}]) as remote:
            with self.assertRaisesRegex(ValueError,'추가한 키'):
                s.server_op('server-add',req,True)
            self.assertEqual(remote.call_args.args[1],dict(op='remove',target=fp,keep=old,version='v2'))

    def test_closed_tunnel_blocks_key(self):
        s.STATE.mkdir()
        (s.STATE/'brain.json').write_text('{}')
        with self.assertRaises(ValueError):
            s.tunnel_guard()

    def test_retire_existing_only(self):
        req=dict(name='existing',fp=s.public('existing')[0])
        with patch.object(s,'agent',return_value=set()):
            s.local_op('retire',req,False)
            self.assertTrue((s.SSH/'existing').exists())
            s.local_op('retire',req,True)
            self.assertEqual(len(list((s.SSH/'maru-retired').glob('*/existing.pub'))),1)
            self.assertFalse((s.SSH/'existing').exists())
            self.assertTrue((s.SSH/'new').is_file())
            with self.assertRaisesRegex(ValueError,'마지막'):
                s.local_op('retire',dict(name='new',fp=s.public('new')[0]),True)

    def test_managed_login(self):
        path=self.home/'agent.plist'
        s.STATE.mkdir()
        (s.STATE/'brain.json').write_text('{}')
        with patch.object(s,'login_file',return_value=path),patch.object(s,'control',return_value=True),patch.object(s,'destination'):
            s.login_op('login-on',True)
            self.assertIn('resume',path.read_text())
            s.login_op('login-off',True)
            self.assertFalse(path.exists())
            path.write_text('external')
            with self.assertRaises(ValueError):
                s.login_op('login-off',True)
            self.assertEqual(path.read_text(),'external')

    def test_server_cycle(self):
        import os
        remote_home=self.home/'remote'
        folder=remote_home/'.ssh'
        folder.mkdir(mode=0o700,parents=True)
        fp,initial=s.public('existing')
        other=s.public('new')[0]
        (folder/'authorized_keys').write_text(initial+' old\n')
        req=dict(name='existing',fp=fp,new='new',target=other,ip='100.100.1.1',user='example')
        original=s.run
        def run(*args,**kwargs):
            if args[0]!='/usr/bin/ssh':
                return original(*args,**kwargs)
            self.assertIn('-oStrictHostKeyChecking=yes',args)
            return subprocess.run(['/usr/bin/python3','-I','-'],env=dict(os.environ,HOME=str(remote_home)),
                                  input=kwargs['data'],capture_output=True,text=True)
        with patch.object(s,'run',side_effect=run),patch.object(s,'destination',return_value=['example']),patch.object(s,'agent',return_value={fp,other}):
            req['version']=s.remote(req,dict(op='list'))['version']
            s.server_op('server-add',req,True)
            req.update(action='server-revoke',name='new',fp=other,target=fp,version=s.remote(req,dict(op='list'))['version'])
            s.server_op('server-revoke',req,True)
            self.assertEqual(s.remote(req,dict(op='list'))['keys'],[other])

    def test_wifi(self):
        import ipaddress
        zone=r"""Test\032Mac._ssh._tcp SRV 0 0 2222 example.local. ; data
Test\032Mac._ssh._tcp SRV 0 0 2222 example.local.
Invalid._ssh._tcp SRV 0 0 22 external.example.org.
Wrong._http._tcp SRV 0 0 22 fake.local.
Evil._ssh._tcp SRV 0 0 22 -x.local.
"""
        lookup="""00:01 Add 1 4 example.local. 192.168.1.5 10
00:01 Add 1 4 example.local. 192.168.1.7 10
00:01 Add 1 4 example.local. 192.168.9.7 10
00:01 Add 1 4 example.local. 192.168.1.8 10
00:01 Rmv 1 4 example.local. 192.168.1.8 0"""
        with patch.object(s,'wifi_network',return_value=('en0',ipaddress.ip_interface('192.168.1.5/24'))),patch.object(s,'browse',side_effect=[zone,lookup]) as browse:
            devices=s.wifi()
            self.assertEqual(browse.call_count,2)
            self.assertEqual([(p['ip'],p['port']) for p in devices],[('192.168.1.7',2222)])
        req=dict(devices[0],user='demo')
        with patch.object(s,'wifi',return_value=devices):
            self.assertEqual(s.destination(req),['-p','2222','demo@192.168.1.7'])
            with self.assertRaises(ValueError):
                s.destination(dict(req,ip='192.168.1.8'))
            with self.assertRaises(ValueError):
                s.destination(dict(req,port=22))

    def test_discovery_partial(self):
        with patch.object(s,'peers',side_effect=ValueError('offline')),patch.object(s,'wifi',return_value=[{'node':'local'}]):
            result=s.discover()
            self.assertEqual(len(result['peers']),1)
            self.assertIn('Tailscale',result['message'])

    def test_interactive(self):
        req=dict(node="peer",user="demo",ip="100.100.1.2",port="22",name="existing",fp=s.public("existing")[0])
        with patch.object(s,'peers',return_value=[dict(node=req['node'],ip=req['ip'],online=True)]):
            cmd=s.interactive_command(req,"connect")
            self.assertIn("-oPreferredAuthentications=publickey,keyboard-interactive,password",cmd)
            self.assertIn("-oStrictHostKeyChecking=ask",cmd)
            self.assertIn("-oNumberOfPasswordPrompts=1",cmd)
            self.assertEqual(cmd[-1],"demo@100.100.1.2")
            self.assertIn(str(s.SSH/'existing'),cmd)
            pwd=s.interactive_command(dict(req,name=""),"password")
            self.assertIn("-oPubkeyAuthentication=no",pwd)
            self.assertNotIn("-i",pwd)
            self.assertNotIn("-oBatchMode=yes",pwd)
            with self.assertRaises(ValueError):
                s.interactive_command(dict(req,user="-oProxyCommand=bad"),"password")
            with self.assertRaises(ValueError):
                s.interactive_command(dict(req,port="22 -L"),"connect")
            with self.assertRaises(ValueError):
                s.interactive_command(dict(req,fp="changed"),"connect")

    def test_ticket(self):
        req=dict(action='password',node='device',ip='100.100.1.2',user='tester',port='22',extra='do-not-save')
        with patch.object(s,'run',return_value=subprocess.CompletedProcess([],0)),patch.object(s,'interactive_command',return_value=['ssh']):
            s.launch_session(req)
            self.assertNotIn("do-not-save",(s.STATE/'session.json').read_text())
            with self.assertRaises(ValueError):
                s.launch_session(req)
            self.assertEqual(s.take_session()['user'],'tester')
            with self.assertRaises(ValueError):
                s.take_session()
            with patch('time.time',return_value=1):
                s.launch_session(req)
            with self.assertRaises(ValueError):
                s.take_session()
