import hashlib
import io
import json
import os
from pathlib import Path
import struct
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

    def request(self,verb,group,**fields):
        with patch.object(library.sys,'stdin',io.TextIOWrapper(io.BytesIO(json.dumps(dict(group=group,**fields)).encode()))):
            return library.main([verb])

    def gguf(self):
        header=struct.pack('<4sIQQ',b'GGUF',3,1,0)
        tensor=struct.pack('<Q1sIQIQ',1,b'x',1,1,0,0)
        return (header+tensor).ljust(64,b'\0')+struct.pack('<f',1.0)

    def test_offline_import_preserves_original_and_selects_destination(self):
        source=self.root/'local mmproj.GGUF'
        source.write_bytes(self.gguf())
        with patch.object(library.ops_transport,'network_allowed',return_value=False),patch.object(backup.token_servers,'connection') as ssh:
            status=library.main(['status'])
            custom=self.request('create','개인용')
            for target in (status['importGroup'],custom['importGroup']):
                result=self.request('import',target,path=str(source))
                self.assertEqual(result['group'],target)
                self.assertNotEqual(result['group'],status['group'])
                copy=self.root/'models'/target/source.name
                self.assertEqual(copy.read_bytes(),self.gguf())
                self.assertFalse(copy.samefile(source))
                self.assertEqual([(m['filename'],m['projector']) for m in result['models']],[(source.name,True)])
                with self.assertRaisesRegex(ValueError,'덮어쓰지'):
                    self.request('import',target,path=str(source))
                self.assertEqual(copy.read_bytes(),self.gguf())
            self.assertEqual(source.read_bytes(),self.gguf())
            self.assertEqual(library.main(['status'])['models'],status['models'])
            ssh.assert_not_called()

    def test_import_rejects_bad_headers_links_and_unsafe_destinations(self):
        source=self.root/'model.gguf'
        target=library.main(['status'])['importGroup']
        for data in (b'GGUF',b'FAIL'+self.gguf()[4:],self.gguf()[:32],b'GGUF'+bytes(64)):
            source.write_bytes(data)
            with self.assertRaises(ValueError):
                self.request('import',target,path=str(source))
        source.write_bytes(self.gguf())
        for group in ('Qwen4','../escape','/tmp','missing'):
            with self.assertRaises(ValueError):
                self.request('import',group,path=str(source))
        alias=self.root/'link.gguf'
        alias.symlink_to(source)
        for name in ('.hidden.gguf','wrong.bin','a:b.gguf'):
            (self.root/name).write_bytes(self.gguf())
        for path in (alias,self.root/'.hidden.gguf',self.root/'wrong.bin',self.root/'a:b.gguf',Path('model.gguf')):
            with self.assertRaises(ValueError):
                self.request('import',target,path=str(path))
        self.assertFalse((self.root/'models').exists())
        outside=self.root/'outside'
        outside.mkdir()
        (self.root/'models').mkdir()
        (self.root/'models'/target).symlink_to(outside)
        with self.assertRaises(ValueError):
            self.request('import',target,path=str(source))
        self.assertEqual(list(outside.iterdir()),[])

    def test_import_rejects_incomplete_metadata_descriptors_and_weight_ranges(self):
        source=self.root/'invalid.gguf'
        target=library.LOCAL_GROUP
        def header(tensors=1,fields=0):
            return struct.pack('<4sIQQ',b'GGUF',3,tensors,fields)
        def tensor(name=b'x',length=1,kind=0,offset=0):
            return struct.pack('<Q1sIQIQ',1,name,1,length,kind,offset)
        for data in (header()+bytes(25), self.gguf()[:-1],
                     header(fields=1)+struct.pack('<Q1sIIQ',1,b'k',9,8,2)+bytes(40),
                     header()+tensor(length=0)+bytes(80), header()+tensor(kind=999)+bytes(80),
                     header()+tensor(offset=32)+bytes(32), header()+tensor(offset=1)+bytes(80),
                     header()+tensor(length=31,kind=2)+bytes(80),
                     header(2)+tensor()+tensor(b'y')+bytes(80)):
            with self.subTest(data=data):
                source.write_bytes(data)
                with self.assertRaisesRegex(ValueError,'GGUF'):
                    self.request('import',target,path=str(source))
                self.assertEqual(source.read_bytes(),data)
                self.assertFalse((self.root/'models'/target).exists())

    def test_import_rejects_invalid_utf8_in_metadata_strings_and_vocabulary(self):
        source=self.root/'text.gguf'
        target=library.LOCAL_GROUP
        def string(value):
            return struct.pack('<Q',len(value))+value
        def model(key,values):
            field=struct.pack('<I',8) if len(values)==1 else struct.pack('<IIQ',9,8,len(values))
            header=(struct.pack('<4sIQQ',b'GGUF',3,1,1)+string(key)+field+b''.join(map(string,values))
                    +struct.pack('<Q1sIQIQ',1,b'x',1,24,0,0))
            return header+bytes(-len(header)%32+96)
        for data in (model(b'general.architecture',[b'\xff']),
                     model(b'tokenizer.ggml.tokens',[b'one',b'\xff']),
                     model(b'tokenizer.ggml.tokens',[b'\xed\x95',b'\x9c']),
                     model(b'general.description',[b'a'*65536+b'\xe2\x82'])):
            source.write_bytes(data)
            with self.assertRaisesRegex(ValueError,'GGUF'):
                self.request('import',target,path=str(source))
            self.assertEqual(source.read_bytes(),data)
            self.assertFalse((self.root/'models'/target).exists())
        data=model(b'tokenizer.ggml.tokens',[b'',b'a'*65535+'한'.encode(),'글'.encode()])
        source.write_bytes(data)
        result=self.request('import',target,path=str(source))
        self.assertEqual([m['bytes'] for m in result['models']],[len(data)])
        self.assertEqual((self.root/'models'/target/source.name).read_bytes(),data)

    def test_import_validates_big_endian_quantized_blocks_with_custom_alignment(self):
        source=self.root/'quantized.gguf'
        key=b'general.alignment'
        header=(struct.pack('>4sIQQQ',b'GGUF',3,1,1,len(key))+key+struct.pack('>II',4,64)
                +struct.pack('>Q1sIQIQ',1,b'x',1,256,12,0))
        data=header.ljust(128,b'\0')+bytes(144)
        source.write_bytes(data[:-1])
        with self.assertRaisesRegex(ValueError,'GGUF'):
            self.request('import',library.LOCAL_GROUP,path=str(source))
        source.write_bytes(data)
        result=self.request('import',library.LOCAL_GROUP,path=str(source))
        self.assertEqual([m['bytes'] for m in result['models']],[len(data)])

    def test_import_never_publishes_changed_source_or_overwrites_racing_file(self):
        source=self.root/'model.gguf'
        source.write_bytes(self.gguf())
        folder=Path(self.request('create','Local')['modelFolder'])
        dest=folder/source.name
        with patch.object(os,'fsync',side_effect=lambda fd: source.write_bytes(b'changed')):
            with self.assertRaisesRegex(ValueError,'원본이 변경'):
                self.request('import','Local',path=str(source))
        self.assertFalse(dest.exists())
        source.write_bytes(self.gguf())
        with patch.object(os,'fsync',side_effect=lambda fd: dest.write_bytes(b'other')):
            with self.assertRaisesRegex(ValueError,'덮어쓰지'):
                self.request('import','Local',path=str(source))
        self.assertEqual(dest.read_bytes(),b'other')
        self.assertEqual(list(self.root.glob('.gguf-*')),[])

    def test_offline_model_switch_classifies_only_local_gguf(self):
        with patch.object(library.ops_transport,'network_allowed',return_value=False),patch.object(backup.token_servers,'connection') as ssh:
            name='로컬 7B'
            group=self.request('create',name)
            folder=self.root/'models'/name
            self.assertEqual(Path(group['modelFolder']),folder)
            self.assertEqual(group['models'],[])
            (folder/'local.gguf').write_bytes(self.gguf())
            (folder/'Local-MMPROJ.GGUF').write_bytes(self.gguf())
            (folder/'truncated.gguf').write_bytes(self.gguf()[:-1])
            (folder/'bad.gguf').write_bytes(b'not a model')
            (folder/'alias.gguf').symlink_to(folder/'local.gguf')
            outside=self.root/'outside.gguf'
            outside.write_bytes(self.gguf())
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
