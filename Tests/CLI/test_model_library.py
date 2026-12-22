import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import model_backup as backup
import model_library as library


class ModelLibrary(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name).resolve()
        root=patch.object(backup,'ROOT',self.root)
        root.start()
        self.addCleanup(root.stop)

    def request(self,verb,group):
        with patch.object(library.sys,'stdin',io.TextIOWrapper(io.BytesIO(json.dumps(dict(group=group)).encode()))):
            return library.main([verb])

    def test_offline_model_switch_classifies_only_local_gguf(self):
        with patch.object(library.ops_transport,'network_allowed',return_value=False),patch.object(backup.token_servers,'connection') as ssh:
            name='로컬 7B'
            group=self.request('create',name)
            folder=self.root/'models'/name
            self.assertEqual(Path(group['modelFolder']),folder)
            self.assertEqual(group['models'],[])
            (folder/'local.gguf').write_bytes(b'GGUF1')
            (folder/'Local-MMPROJ.GGUF').write_bytes(b'GGUF2')
            (folder/'bad.gguf').write_bytes(b'not a model')
            (folder/'alias.gguf').symlink_to(folder/'local.gguf')
            outside=self.root/'outside.gguf'
            outside.write_bytes(b'GGUF3')
            os.link(outside,folder/'linked.gguf')
            (folder/'nested.gguf').mkdir()
            self.assertEqual(self.request('create','Second')['models'],[])
            rows=self.request('select',name)['models']
            self.assertEqual({r['filename']:r['projector'] for r in rows},{'local.gguf':False,'Local-MMPROJ.GGUF':True})
            status=library.main(['status'])
            self.assertEqual(status['models'],backup.items())
            self.assertEqual(status['group'],'Qwen4')
            self.assertCountEqual(status['groups'],['Qwen4',name,'Second'])
            ssh.assert_not_called()

    def test_model_names_cannot_escape_or_redirect_the_library(self):
        for name in ['../escape','/tmp','a/b','a:b','Qwen4','qwen4','.hidden','a\\nb','a'*65]:
            with self.subTest(name=name),self.assertRaises(ValueError):
                self.request('create',name)
        outside=self.root/'outside'
        outside.mkdir()
        models=self.root/'models'
        models.symlink_to(outside)
        with self.assertRaises(ValueError):
            self.request('create','New')
        models.unlink()
        models.mkdir()
        (models/'Link').symlink_to(outside)
        for verb in ('select','create'):
            with self.assertRaises(ValueError):
                self.request(verb,'Link')
        self.assertEqual(library.groups(self.root),['Qwen4'])
        self.assertEqual(list(outside.iterdir()), [])

    def test_stream_rejects_corrupt_truncated_and_trailing_data(self):
        data=b'GGUF'+b'x'*backup.CHUNK
        checksum=hashlib.sha256(data).hexdigest().encode()
        for raw in (data[:-1],data+b'0'*64,data+checksum+b'x'):
            with self.assertRaises(ValueError):
                backup.stream(io.BytesIO(raw),io.BytesIO(),len(data))

    def test_target_reader_and_approval_use_same_file(self):
        # Run the standalone reader against a miniature file, without SSH.
        src=self.root/'server/models'
        src.mkdir(parents=True)
        name=backup.brain.MODEL
        original=src/name
        original.write_bytes(b'GGUF1')
        prefix=f"HOME=Path({str(src.parent)!r})\ndef listener_files(): return {b'n'+bytes(original)!r}\n"
        script=backup.worker_source()+prefix
        with patch.object(backup.token_servers,'connection',return_value=['/usr/bin/python3','-I','-B','-']),patch.object(backup,'worker_source',return_value=script):
            plan=backup.transfer('model')
            original.write_bytes(b'GGUF22')
            with self.assertRaises(ValueError):
                backup.transfer('model',plan['token'])
            self.assertFalse((self.root/name).exists())
            token=backup.transfer('model')['token']
            backup.transfer('model',token)
            self.assertEqual((self.root/name).read_bytes(),original.read_bytes())
            self.assertEqual((self.root/(name+'.sha256')).read_text().split()[0],hashlib.sha256(original.read_bytes()).hexdigest())
            with self.assertRaises(ValueError):
                backup.transfer('model',token)
            self.assertEqual([m['id'] for m in backup.items() if m['backedUp']],['model'])

    def test_offline_and_unapproved_paths(self):
        with patch.object(library.ops_transport,'network_allowed',return_value=False),patch.object(backup.token_servers,'connection') as ssh:
            for verb,body in [('plan',{'id':'model'}),('adapter-plan',{'repo':'a/b','revision':'main'}),('backup',{'id':'projector'})]:
                with self.assertRaises(ValueError):
                    library.action(verb,body)
            ssh.assert_not_called()
        with self.assertRaises(ValueError):
            backup.transfer('../other.gguf')
