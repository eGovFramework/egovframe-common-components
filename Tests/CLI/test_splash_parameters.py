import json
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import splash_parameters as params


class SplashParameters(unittest.TestCase):
    def test_counts_all_target_shards_only_and_rejects_stale_manifest(self):
        with TemporaryDirectory() as temp, patch.object(params, 'ROOT', Path(temp)):
            root = Path(temp) / 'model'
            files = {}
            for group, size in [('target/one', 20), ('target/two', 30), ('draft/one', 70)]:
                file = root / (group + '.gguf')
                file.parent.mkdir(parents=True, exist_ok=True)
                header = (pack('<4sIQQ', b'GGUF', 3, 1, 1) + pack('<Q1sIIQQ1s', 1, b'k', 9, 8, 1, 1, b'a') +
                          pack('<Q1sIQQIQ', 1, b't', 2, size, 5, 0, 0))
                file.write_bytes(header + bytes(-len(header) % 32 + size * 5 * 4))
                info = file.stat()
                files[group + '.gguf'] = dict(bytes=info.st_size, mtime_ns=info.st_mtime_ns)
            (root / 'model.json').write_text(json.dumps(dict(model='demo', target_format='gguf', files=files)))
            self.assertEqual(params.lookup('demo'), 250)
            self.assertIsNone(params.lookup('other'))
            (root / 'target/two.gguf').write_bytes(b'GGUF')
            self.assertIsNone(params.lookup('demo'))
