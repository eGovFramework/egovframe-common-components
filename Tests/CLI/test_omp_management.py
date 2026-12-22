import hashlib
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch
import workbench as w


class Management(TestCase):
    def test_repair(self):
        with TemporaryDirectory() as tmp:
            home=Path(tmp).resolve()
            with patch.multiple(w,STATE=home,LINK=home/'omp'),patch.dict(os.environ,PATH=str(home)):
                binary=home/'mise/installs/github-can1357-oh-my-pi/1.0.0/omp'
                binary.parent.mkdir(parents=True)
                binary.write_bytes(b'original')
                binary.chmod(0o700)
                w.LINK.symlink_to(binary)
                record=w.receipt("omp")
                record.write_text(json.dumps(dict(file=w.fingerprint(binary),version="1.0.0")))
                binary.write_bytes(b'updated')
                release=dict(tag_name="v1.0.1",assets=[dict(name="omp-darwin-arm64",digest="sha256:incorrect")])
                with patch.object(w,'declared',return_value=True), patch.object(w,'run') as run:
                    run.return_value=json.dumps(release)
                    with self.assertRaises(ValueError):
                        w.change(home,'repair','omp')
                    self.assertEqual(json.loads(record.read_text())["version"],"1.0.0")
                    release["assets"][0]["digest"]="sha256:"+hashlib.sha256(binary.read_bytes()).hexdigest()
                    run.return_value=json.dumps(release)
                    self.assertEqual(w.change(home,'repair','omp'),'1.0.1')
                    self.assertEqual(w.inspect(home,'omp')['status'],'MARU 관리')
                    with patch.object(w,'mise') as mise:
                        w.change(home,'remove','omp')
                        mise.assert_called_once_with('uninstall',w.OMP+'@1.0.0')

    def test_launch_selected(self):
        import local_ai as ai
        base="http://127.0.0.1:8080/v1"
        name=ai.provider(base)
        data=dict(providers={name:ai.entry(base,["local/test"],True)})
        state=dict(auth=True,models=["local/test","other"],base=base)
        with patch.object(ai,"check",return_value=state),patch.object(ai,"catalog",return_value=("",data)),patch.object(w,"open_omp") as launch:
            with self.assertRaises(ValueError):
                ai.open_model(base,"other",True)
            with self.assertRaises(ValueError):
                ai.open_model(base,"local/test",False)
            launch.assert_not_called()
            ai.open_model(base,"local/test",True)
            launch.assert_called_once_with(name+"/local/test")

    def test_ghostty_args(self):
        with TemporaryDirectory() as tmp, patch.object(w,"STATE",Path(tmp).resolve()/"packages"), \
                patch.object(w,"repo",return_value=Path(tmp).resolve()), patch.object(w,"run") as run, \
                patch.object(w.shutil,"which",return_value="/tmp/omp"), patch.object(Path,"is_file",return_value=True):
            settings = w.STATE.parent/"session-permissions.json"
            settings.write_text(json.dumps(dict(default="read", projects={})))
            settings.chmod(0o600)
            w.open_omp("maru-example/local/test")
            args = run.call_args.args
            self.assertIn("--offline", args)
            self.assertEqual(args[args.index("--model")+1], "maru-example/local/test")
            self.assertEqual(args[args.index("--tools")+1], "read,grep,glob")
            self.assertNotIn("--auto-approve", args)
