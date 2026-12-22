import hashlib
import io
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
