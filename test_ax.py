import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler,HTTPServer
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
import ax_fleet as f


class Fleet(unittest.TestCase):
    def test_loopback(self):
        seen = []
        class Handler(BaseHTTPRequestHandler):
            def log_message(self,*args):
                pass
            def do_GET(self):
                seen.append(self.path)
                self.send_response(200 if self.headers["Authorization"]=="Bearer sample" else 401)
                self.end_headers()
                self.wfile.write(json.dumps({"data":[{"id":"local/qwen"}]}).encode())
            def do_POST(self):
                seen.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"choices":[{"message":{"content":"ok"}}]}')
        with HTTPServer(("127.0.0.1",0),Handler) as server,tempfile.TemporaryDirectory() as tmp,patch.object(f,"PORT",server.server_port),patch.object(f,"CACHE",Path(tmp)),patch.object(f,"token",return_value="sample"),patch.object(f.network,"read_profile",return_value=("personal",{"valid":True})):
            threading.Thread(target=server.serve_forever,daemon=True).start()
            try:
                dev = dict(role="brain",id="mini")
                cfg = f.validate(dict(devices=[dev],model="local/qwen",brain="mini"))
                f.cached(dev).write_text(json.dumps(dict(role="brain",ts=datetime.now(timezone.utc).isoformat(),counts={"OK":1},overall="OK")))
                self.assertEqual(f.infer(cfg,"hello"),"ok")
                self.assertEqual(seen[-1]["brain_fact_check"],"off")
                cfg["model"]="other"
                with self.assertRaises(ValueError):
                    f.infer(cfg,"private")
                self.assertEqual(len(seen),4)
            finally:
                server.shutdown()

    def test_reject(self):
        with self.assertRaises(ValueError):
            f.validate(dict(devices=[dict(id="mini",role="brain",host="-o",path="/x/latest.json")]))
        with patch.object(f.network,"read_profile",return_value=("public",{})),self.assertRaises(ValueError):
            f.infer({},"private")


class Agents(unittest.TestCase):
    def test_flow(self):
        import ax_agents as a
        with tempfile.TemporaryDirectory() as tmp,patch.object(a,"ROOT",Path(tmp)/"tasks"):
            root = Path(tmp).resolve()/"repo"
            root.mkdir()
            a.git(root,"init","-b","main")
            a.git(root,"-c","user.name=Test","-c","user.email=test@example.org","commit","--allow-empty","-m","init")
            work = Path(a.start(root,"demo"))
            base = work.parent
            record = json.loads((base/"task.json").read_text())
            for i in range(3):
                a.run_job(base,record,["/usr/bin/false"],"test")
            self.assertEqual(record["status"],"중지")
            a.transition(base,record,"resume")
            a.run_job(base,record,["/usr/bin/true"],"test")
            for role in a.ROLES:
                a.transition(base,record,"advance")
            (work/"new").touch()
            with self.assertRaises(ValueError):
                a.merge(root,base,record,record["tested"])
            (work/"new").unlink()
            a.merge(root,base,record,record["tested"])
            self.assertTrue(Path(a.archive(base,record)).exists())
