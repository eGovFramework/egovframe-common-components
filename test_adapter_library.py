import hashlib
import io
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import adapter_library as a


REPO = 'owner/model'
SHA = '1' * 40
CONFIG = 'adapter_config.json'
WEIGHTS = 'adapter_model.safetensors'


def tensors():
    header = json.dumps({f'module.lora_{letter}.weight': dict(dtype='F32', shape=[1, 1], data_offsets=span)
                         for letter, span in [('A', [0, 4]), ('B', [4, 8])]}).encode()
    header += b' ' * (-len(header) % 8)
    return len(header).to_bytes(8, 'little') + header + bytes(8)


class AdapterLibrary(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / 'library'
        self.files = {CONFIG: b'{"peft_type":"LORA"}', WEIGHTS: tensors()}
        self.meta = dict(id=REPO, sha=SHA, gated=False, private=False)
        self.metadata()
        self.requests = []
        network = patch.object(a, '_response', self.respond)
        network.start()
        self.addCleanup(network.stop)

    def metadata(self):
        config, weights = self.files[CONFIG], self.files[WEIGHTS]
        blob = hashlib.sha1(b'blob %d\0' % len(config) + config).hexdigest()
        self.meta['siblings'] = [dict(rfilename=CONFIG, size=len(config), blobId=blob),
                                 dict(rfilename=WEIGHTS, size=len(weights), lfs=dict(
                                     size=len(weights), sha256=hashlib.sha256(weights).hexdigest())),
                                 dict(rfilename='pytorch_model.bin', size=10**10)]

    def respond(self, url):
        self.requests.append(url)
        if url == f'https://huggingface.co/api/models/{REPO}/revision/main?blobs=true':
            return io.BytesIO(json.dumps(self.meta).encode())
        prefix = f"https://huggingface.co/{REPO}/resolve/{self.meta['sha']}/"
        self.assertTrue(url.startswith(prefix))
        return io.BytesIO(self.files[url[len(prefix):]])

    def install(self):
        result = a.plan(self.root, REPO, '')
        self.assertIn(self.meta['sha'], result['preview'])
        a.download(self.root, REPO, 'main', result['token'])
        return next(row for row in a.adapters(self.root) if row['revision'] == self.meta['sha'])

    def test_pinned_originals_and_single_local_selection(self):
        one = self.install()
        self.assertEqual(one['bytes'], sum(map(len, self.files.values())))
        self.meta['sha'] = '2' * 40
        two = self.install()
        before = self.requests.copy()
        a.edit(self.root, one['id'], 0.25, True)
        a.edit(self.root, two['id'], 2, True)
        rows = {row['id']: row for row in a.adapters(self.root)}
        self.assertEqual(rows[one['id']], dict(one, scale=0.25, enabled=False))
        self.assertEqual(rows[two['id']], dict(two, scale=2, enabled=True))
        self.assertEqual(before, self.requests)
        for row in rows.values():
            path = self.root / 'adapters' / row['id']
            for filename, body in self.files.items():
                self.assertEqual((path / filename).read_bytes(), body)
            self.assertEqual(json.loads((path / 'preset.json').read_text())['scale'], row['scale'])
        with self.assertRaises(ValueError):
            a.plan(self.root, REPO, 'main')

    def test_model_presets_share_originals_not_candidates_or_scales(self):
        one = self.install()
        a.edit(self.root, one['id'], 0.25, True)
        original = self.root/'adapters'/one['id']
        legacy = json.loads((original/'preset.json').read_bytes())
        legacy.pop('linked', None)
        (original/'preset.json').write_text(json.dumps(legacy))
        before = {p.name: p.read_bytes() for p in original.iterdir()}
        group = 'Local 7B'
        folder = self.root/'models'/group
        folder.mkdir(parents=True)
        self.assertFalse(a.adapters(self.root, group)[0]['linked'])
        self.meta['sha'] = '2' * 40
        plan = a.plan(self.root, REPO, 'main')
        a.download(self.root, REPO, 'main', plan['token'], group)
        two = next(row for row in a.adapters(self.root) if row['id'] != one['id'])
        self.assertFalse(two['linked'])
        requests = self.requests.copy()
        a.edit(self.root, one['id'], 2, True, group)
        a.edit(self.root, two['id'], 0.5, True, group)
        rows = {r['id']: r for r in a.adapters(self.root, group)}
        self.assertEqual(rows[one['id']], dict(one, scale=2, enabled=False))
        self.assertEqual(rows[two['id']], dict(two, linked=True, scale=0.5, enabled=True))
        self.assertEqual([r for r in a.adapters(self.root) if r['enabled']], [dict(one, scale=0.25, enabled=True)])
        self.assertEqual(before, {p.name: p.read_bytes() for p in original.iterdir()})
        scaled = folder/'presets'/one['id']/'adapter_config.scaled.json'
        self.assertEqual(json.loads(scaled.read_bytes())['lora_alpha'], 16)
        self.assertEqual(requests, self.requests)

    def test_group_preset_symlinks_never_receive_updates(self):
        item = self.install()
        folder = self.root/'models'/'Local'
        folder.mkdir(parents=True)
        outside = self.root/'outside'
        outside.mkdir()
        for link in (folder/'presets', folder/'presets'/item['id']):
            link.parent.mkdir(exist_ok=True)
            link.symlink_to(outside)
            with self.assertRaises(ValueError):
                a.edit(self.root, item['id'], 1, True, 'Local')
            link.unlink()
        preset = folder/'presets'/item['id']
        preset.mkdir()
        (preset/'adapter_config.scaled.json').symlink_to(outside/'scaled')
        with self.assertRaises(ValueError):
            a.edit(self.root, item['id'], 1, True, 'Local')
        self.assertEqual(list(outside.iterdir()), [])

    def test_scale_uses_original_alpha_including_layer_overrides(self):
        self.files[CONFIG] = b'{"peft_type":"LORA","lora_alpha":16,"alpha_pattern":{"layer":4}}'
        self.metadata()
        item = self.install()
        for scale in (0.25, 2.0):
            a.edit(self.root, item['id'], scale, False)
            folder = self.root/'adapters'/item['id']
            scaled = json.loads((folder/'adapter_config.scaled.json').read_text())
            self.assertEqual((scaled['lora_alpha'], scaled['alpha_pattern']['layer']), (16*scale, 4*scale))
            self.assertEqual((folder/CONFIG).read_bytes(), self.files[CONFIG])

    def test_changed_commit_or_digest_requires_new_approval(self):
        token = a.plan(self.root, REPO, 'main')['token']
        self.meta['sha'] = '3' * 40
        with self.assertRaises(ValueError):
            a.download(self.root, REPO, 'main', token)
        self.meta['sha'] = SHA
        self.meta['siblings'][1]['lfs']['sha256'] = 'a' * 64
        with self.assertRaises(ValueError):
            a.download(self.root, REPO, 'main', token)
        self.assertFalse(any('/resolve/' in url for url in self.requests))
        self.assertFalse(self.root.exists())

    def test_corruption_truncation_and_overflow_never_publish(self):
        token = a.plan(self.root, REPO, 'main')['token']
        for filename in self.files:
            original = self.files[filename]
            for altered in (original[:-1], original + b'x', original[:-1] + b'!'):
                with self.subTest(filename=filename, length=len(altered)), self.assertRaises(ValueError):
                    self.files[filename] = altered
                    a.download(self.root, REPO, 'main', token)
                self.assertEqual(list((self.root / 'adapters').iterdir()), [])
            self.files[filename] = original

    def test_even_hash_matching_pickles_and_other_peft_types_are_rejected(self):
        for name, body in [(WEIGHTS, b'not safetensors'), (CONFIG, b'{"peft_type":"IA3"}'),
                           (WEIGHTS, tensors().replace(b'F32', b'F16'))]:
            with patch.dict(self.files, {name: body}):
                self.metadata()
                with self.assertRaises(ValueError):
                    self.install()
                self.assertEqual(a.adapters(self.root), [])

    def test_invalid_input_and_symlinks_do_not_access_network_or_change_presets(self):
        for repo, rev in [('https://example.org/a', 'main'), ('../x', 'main'), (REPO, '../x'), (REPO, 'v?key=secret')]:
            with self.assertRaises(ValueError):
                a.plan(self.root, repo, rev)
        self.assertFalse(self.requests)
        row = self.install()
        for scale, enabled in [(float('nan'), True), (True, True), (2.1, True), (-1, False), (1, 'true')]:
            with self.assertRaises(ValueError):
                a.edit(self.root, row['id'], scale, enabled)
        self.assertEqual(a.adapters(self.root), [row])
        preset = self.root / 'adapters' / row['id'] / 'preset.json'
        outside = self.root / 'outside'
        preset.rename(outside)
        preset.symlink_to(outside)
        with self.assertRaises(ValueError):
            a.edit(self.root, row['id'], 0.5, True)
        self.assertFalse(json.loads(outside.read_text())['enabled'])

    def test_metadata_rejects_private_gated_mismatch_missing_hash_and_combined_limit(self):
        for key, value in [('id', 'other/name'), ('gated', 'auto'), ('private', True), ('sha', 'main')]:
            with patch.dict(self.meta, {key: value}), self.assertRaises(ValueError):
                a.plan(self.root, REPO, 'main')
        weights = self.meta['siblings'][1]
        with patch.dict(weights['lfs'], sha256=''), self.assertRaises(ValueError):
            a.plan(self.root, REPO, 'main')
        weights['size'] = weights['lfs']['size'] = 512 * 1024 * 1024
        with self.assertRaises(ValueError):
            a.plan(self.root, REPO, 'main')


class RedirectPolicy(unittest.TestCase):
    def test_untrusted_redirect_is_never_requested_or_exposed(self):
        for bad in ('http://huggingface.co', 'https://huggingface.co.evil.org',
                    'https://secret@huggingface.co', 'https://huggingface.co:8080'):
            with patch.object(a.http.client, 'HTTPSConnection') as connection:
                response = connection.return_value.getresponse.return_value.__enter__.return_value
                response.status = 302
                response.getheader.return_value = bad + '/data?signature=secret'
                with self.assertRaises(ValueError) as error:
                    with a._response('https://huggingface.co/file'):
                        self.fail('unexpected response')
                self.assertNotIn('secret', str(error.exception))
                self.assertEqual(connection.call_count, 1)
