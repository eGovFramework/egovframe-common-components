import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import local_ai as ai
import splash_auth as s


class Splash(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home=Path(tmp.name)
        self.profile=dict(node="peer",host="test-brain",ip="100.100.1.2",alias="192.168.1.22",
                          user="example",name="testing",fp="test",hostfp="known")
        self.base="http://100.100.1.2:8080/v1"
        for mod,key,value in [(ai,'HOME',home),(s,'FILE',home/'brain.json')]:
            item=patch.object(mod,key,value)
            item.start()
            self.addCleanup(item.stop)
        s.FILE.write_text(json.dumps(self.profile))
        s.FILE.chmod(0o600)

    def test_scope(self):
        self.assertEqual(s.resolve("192.168.1.22"),self.base)
        self.assertEqual(s.resolve("100.100.1.2:8080/v1"),self.base)
        self.assertIsNone(s.match("http://100.100.1.2:8000/v1"))
        self.assertIsNone(s.match("http://100.100.1.3:8080/v1"))
        with self.assertRaises(ValueError):
            s.resolve("192.168.1.23")
        with self.assertRaises(ValueError):
            s.resolve("192.168.1.22:9000")

    def test_node_changed(self):
        with patch.object(s.ssh,'peers',return_value=[dict(self.profile,node="other",online=True)]):
            with self.assertRaises(ValueError):
                s.verify(self.profile)

    def test_no_secret_output(self):
        success=dict(models=['fixture'],base=self.base)
        with patch.object(s,'verify'),patch.object(s,'read_service',return_value='private-fixture'),patch.object(ai,'allowed'), \
                patch.object(ai,'check',return_value=success),patch.object(s,'store') as save:
            result=s.import_verified(self.base,self.profile)
            save.assert_called_once()
            self.assertNotIn('private-fixture',json.dumps(result))

    def test_bad_response_never_replaces(self):
        with patch.object(s,'verify'),patch.object(s,'read_service',return_value='private-fixture'),patch.object(ai,'allowed'), \
                patch.object(ai,'check',side_effect=ValueError("HTTP 401")),patch.object(s,'store') as save:
            with self.assertRaises(ValueError):
                s.import_verified(self.base,self.profile)
            save.assert_not_called()

    def test_refresh_only_on_auth_failure(self):
        with patch.object(ai,'check',return_value={'models':['ok']}),patch.object(s,'import_verified') as fetch:
            self.assertEqual(ai.connect(self.base,True)['models'],['ok'])
            fetch.assert_not_called()
        with patch.object(ai,'check',side_effect=ai.AuthenticationNeeded()),patch.object(s,'import_verified',return_value={'source':'ssh'}) as fetch:
            for url,enabled in [(self.base,False),('http://100.100.1.3:8080/v1',True),(self.base,1)]:
                with self.assertRaises(ai.AuthenticationNeeded):
                    ai.connect(url,enabled)
            fetch.assert_not_called()
            self.assertEqual(ai.connect(self.base,True)['source'],'ssh')
            fetch.assert_called_once()
        with patch.object(ai,'check',side_effect=ValueError('offline')),patch.object(s,'import_verified') as fetch:
            with self.assertRaises(ValueError):
                ai.connect(self.base,True)
            fetch.assert_not_called()

    def test_manual_fallback(self):
        with patch.object(ai,'check',side_effect=ai.AuthenticationNeeded()),patch.object(s,'import_verified',side_effect=ValueError('sensitive error')):
            with self.assertRaisesRegex(ValueError,'직접 입력') as caught:
                ai.connect(self.base,True)
            self.assertNotIn('sensitive',str(caught.exception))

    def test_question(self):
        selected="local/test"
        req=dict(model=selected,prompt="hello",auth=True,confirmed=self.base,folder="")
        ep=dict(base=self.base,auth=True,models=["test",selected],entries=[dict(id=selected)])
        with patch.object(ai,"check",return_value=ep),patch.object(ai,"key",return_value="fixture"), \
                patch.object(ai,"allowed"),patch.object(ai,"completion",return_value="ok") as post:
            for bad in [dict(model="unknown"),dict(confirmed="other"),dict(auth=False),dict(prompt=" "),
                        dict(folder="/tmp/not-a-personal-project"),dict(prompt="a"*8193)]:
                with self.assertRaises(ValueError):
                    ai.ask(self.base,dict(req,**bad))
            post.assert_not_called()
            self.assertEqual(ai.ask(self.base,req),dict(model=selected,answer="ok"))
            post.assert_called_once_with(self.base,selected,"hello","fixture",entries=ep['entries'])

    def test_local_chat_transport(self):
        from http.server import HTTPServer,BaseHTTPRequestHandler
        from threading import Thread
        sent=[]
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*args):
                pass
            def do_POST(self):
                sent.append((self.path,json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"choices":[{"message":{"content":"ok"}}]}')
        with HTTPServer(("127.0.0.1",0),Handler) as server:
            Thread(target=server.handle_request,daemon=True).start()
            self.assertEqual(ai.completion("http://127.0.0.1:%d/v1"%server.server_port,"test","hello",None),"ok")
        self.assertEqual(sent[0][0],"/v1/chat/completions")
        self.assertEqual(sent[0][1]["model"],"test")
        self.assertEqual(sent[0][1]["messages"],[dict(role="user",content="hello")])
