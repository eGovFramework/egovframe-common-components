"""Exercise a temporary loopback endpoint and the installed omp without touching user settings.

Run from the repository root: PYTHONPATH=Sources/CLI /usr/bin/python3 -B Tests/Mac/test-omp.py
"""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import os
import subprocess
import tempfile
import threading
from unittest.mock import patch
import local_ai as ai


class Models(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def do_GET(self):
        if self.path!="/v1/models":
            # omp can request optional server metadata during catalog loading.
            self.send_response(404)
            self.end_headers()
            return
        if self.headers.get("Authorization")!="Bearer temporary":
            self.send_response(401)
            self.end_headers()
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"test-model"}]}')


with tempfile.TemporaryDirectory() as tmp, HTTPServer(("127.0.0.1",0),Models) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    endpoint = "127.0.0.1:"+str(server.server_port)
    exe = Path.home()/".local/bin/omp"
    home = Path(tmp)
    with patch.object(ai,"HOME",home), patch.object(ai,"key",return_value="temporary"), \
            patch.object(ai.network,"read_profile",return_value=("personal",{"valid":True})):
        checked = ai.check(endpoint)
        assert checked["auth"] and checked["models"]==["test-model"]
        result = ai.register(endpoint,"test-model",True)
        raw = ai.catalog()[0]
        assert "temporary" not in raw
        cli = subprocess.run([exe,"models",result["provider"],"--no-extensions","--json"],
            cwd=home,env=dict(HOME=tmp,PATH="/usr/bin:/bin:/usr/sbin:/sbin",USER=os.environ["USER"]),
            timeout=40,capture_output=True,check=True)
        assert result["selector"] in [m["selector"] for m in json.loads(cli.stdout)["models"]]
        ai.remove(result["provider"],raw)
        assert not ai.catalog()[1]["providers"]
        after = subprocess.run([exe,"models","--no-extensions","--json"],
            cwd=home,env=dict(HOME=tmp,PATH="/usr/bin:/bin:/usr/sbin:/sbin",USER=os.environ["USER"]),
            timeout=40,capture_output=True,check=True)
        assert result["selector"] not in [m["selector"] for m in json.loads(after.stdout)["models"]]
        server.shutdown()
        print("Authenticated model discovery, omp catalog and removal PASS")
