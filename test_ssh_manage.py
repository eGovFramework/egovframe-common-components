import unittest, tempfile, subprocess, json
from pathlib import Path
from unittest.mock import patch
import ssh_manage as s


class Keys(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home=Path(tmp.name)
        for attr,value in [('SSH',self.home/'.ssh'),('STATE',self.home/'state')]:
            p=patch.object(s,attr,value)
            p.start()
            self.addCleanup(p.stop)
        s.SSH.mkdir(mode=0o700)
        for name in ('existing','new'):
            subprocess.run(['/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-f',s.SSH/name],check=True)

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

    def test_github(self):
        fp=s.public('new')[0]
        old=s.public('existing')[0]
        req=dict(name='new',fp=fp,target=old,account='leejongyoung')
        with patch.object(s,'github',return_value=('leejongyoung',[dict(fp=fp,id=9),dict(fp=old,id=8)])),patch.object(s,'github_test',side_effect=ValueError),patch.object(s,'gh') as api:
            with self.assertRaises(ValueError):
                s.github_op('gh-revoke',req,True)
            api.assert_not_called()
        with patch.object(s,'github',return_value=('leejongyoung',[dict(fp=old,id=8)])),patch.object(s,'gh') as api:
            with self.assertRaises(ValueError):
                s.github_op('gh-revoke',req,True)
            api.assert_not_called()
        with patch.object(s,'github',side_effect=[('leejongyoung',[dict(fp=fp,id=9),dict(fp=old,id=8)]),('leejongyoung',[dict(fp=fp,id=9)])]),patch.object(s,'github_test'),patch.object(s,'gh') as api:
            s.github_op('gh-revoke',req,True)
            api.assert_called_once_with('user/keys/8','DELETE')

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
        with patch.object(s,'run',side_effect=run),patch.object(s,'destination',return_value=['example']):
            req['version']=s.remote(req,dict(op='list'))['version']
            s.server_op('server-add',req,True)
            req.update(name='new',fp=other,target=fp,version=s.remote(req,dict(op='list'))['version'])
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
