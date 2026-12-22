"""Anonymous, pinned Hugging Face PEFT downloads and local-only presets."""
from contextlib import contextmanager
from functools import wraps
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import tempfile
import unicodedata
from urllib.parse import quote, urljoin, urlsplit


_CONFIG = 'adapter_config.json'
_WEIGHTS = 'adapter_model.safetensors'
_LIMIT = 512 * 1024 * 1024
_JSON_LIMIT = 8 * 1024 * 1024
_HUB = 'https://huggingface.co'
_HOSTS = {'huggingface.co', 'cdn-lfs.huggingface.co', 'cdn-lfs.hf.co',
          'cdn-lfs-us-1.hf.co', 'cdn-lfs-eu-1.hf.co', 'cas-bridge.xethub.hf.co',
          'us.aws.cdn.hf.co', 'eu.aws.cdn.hf.co'}


class _Problem(ValueError):
    pass


def _check(condition, message='LoRA 파일이나 메타데이터 형식을 확인하세요.'):
    if not condition:
        raise _Problem(message)


def _public(fn):
    @wraps(fn)
    def run(*args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except _Problem as error:
            raise ValueError(str(error)) from None
        except (OSError, http.client.HTTPException, ValueError, RecursionError, OverflowError):
            # Neither filesystem paths nor signed CDN URLs belong in the CLI response.
            raise ValueError('LoRA 처리에 실패했습니다. 연결과 저장 공간, 파일 형식을 확인하세요.') from None
    return run


def _name(value):
    return (isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}', value)
            and '..' not in value and '--' not in value and not value.endswith(('.', '-', '.git'))
            and not re.fullmatch(r'hf_[A-Za-z0-9]{20,}', value))


def _repo(repo):
    _check(isinstance(repo, str) and repo.count('/') == 1 and all(map(_name, repo.split('/'))),
           '공개 Hugging Face 저장소를 owner/name 형식으로 입력하세요.')


def _hex(value, length):
    return isinstance(value, str) and len(value) == length and re.fullmatch('[a-f0-9]+', value)


def _object(data):
    value = json.loads(data.decode('utf-8'))
    _check(isinstance(value, dict))
    return value


@contextmanager
def _response(url):
    # Direct TLS only: no environment proxies, netrc, cookies or inherited auth.
    for _ in range(6):
        parts = urlsplit(url)
        _check(parts.scheme == 'https' and parts.netloc in _HOSTS and parts.path.startswith('/'),
               '허용되지 않은 다운로드 주소입니다.')
        conn = http.client.HTTPSConnection(parts.netloc, timeout=30)
        try:
            conn.request('GET', parts.path + ('?' + parts.query if parts.query else ''))
            with conn.getresponse() as response:
                if response.status in (301, 302, 303, 307, 308):
                    location = response.getheader('Location')
                    _check(location)
                    url = urljoin(url, location)
                    continue
                _check(response.status == 200, '공개 저장소와 리비전, 다운로드 권한을 확인하세요.')
                yield response
                return
        finally:
            conn.close()
    raise _Problem('다운로드 주소 변경 횟수를 초과했습니다.')


def _size(size):
    _check(type(size) is int and 0 < size <= _LIMIT, 'LoRA 파일은 합계 512 MiB 이하여야 합니다.')
    return size


def _files(rows):
    _check(isinstance(rows, list))
    result = {}
    for row in rows:
        _check(isinstance(row, dict))
        name = row.get('rfilename')
        if name not in (_CONFIG, _WEIGHTS):
            continue
        _check(name not in result)
        size = _size(row.get('size'))
        if 'lfs' in row:
            lfs = row['lfs']
            _check(isinstance(lfs, dict) and lfs.get('size') == size and _hex(lfs.get('sha256'), 64))
            digest = lfs['sha256']
        else:
            _check(_hex(row.get('blobId'), 40))
            digest = row['blobId']
        result[name] = dict(size=size, digest=digest)
    _check(len(result) == 2, '저장소 최상위에 adapter_config.json과 단일 adapter_model.safetensors가 필요합니다.')
    _size(sum(item['size'] for item in result.values()))
    _check(result[_CONFIG]['size'] <= _JSON_LIMIT, 'LoRA 설정 파일이 너무 큽니다.')
    return result


def _identity(repo, sha):
    return hashlib.sha256(f'{repo}@{sha}'.encode()).hexdigest()


DEFAULT_GROUP = 'Qwen4'


def valid_group(name):
    return (isinstance(name, str) and name.casefold() != DEFAULT_GROUP.casefold()
            and re.fullmatch(r'[A-Za-z0-9가-힣][A-Za-z0-9가-힣 ._-]{0,63}', unicodedata.normalize('NFC', name))
            and '..' not in name and not name.endswith((' ', '.')))


def group_folder(root, group):
    root = Path(root)
    _check(not root.is_symlink(), '보관함 링크를 확인하세요.')
    if group == DEFAULT_GROUP:
        return root
    _check(valid_group(group), '모델 이름을 확인하세요.')
    folder = root / 'models' / group
    _check(not folder.parent.is_symlink() and not folder.is_symlink() and folder.is_dir(),
           '모델 폴더를 확인하세요.')
    return folder


def _folder(root):
    root = Path(root)
    folder = root / 'adapters'
    _check(not root.is_symlink() and not folder.is_symlink(), 'LoRA 저장 폴더를 확인하세요.')
    return folder


def _resolve(root, repo, revision):
    _repo(repo)
    if revision == '':
        revision = 'main'
    _check(isinstance(revision, str) and len(revision) <= 128 and all(map(_name, revision.split('/'))),
           '브랜치, 태그 또는 커밋을 확인하세요.')
    folder = _folder(root)
    with _response(f'{_HUB}/api/models/{repo}/revision/{quote(revision, safe="")}?blobs=true') as response:
        data = response.read(_JSON_LIMIT + 1)
    _check(len(data) <= _JSON_LIMIT)
    info = _object(data)
    sha = info.get('sha')
    _check(info.get('id') == repo and info.get('private') is False and info.get('gated') is False
           and _hex(sha, 40) and (not _hex(revision, 40) or revision == sha),
           '인증 없이 접근 가능한 공개 저장소와 커밋을 확인하세요.')
    files = _files(info.get('siblings'))
    key = _identity(repo, sha)
    _check(not os.path.lexists(folder / key), '이미 저장된 LoRA입니다. 원본을 덮어쓰지 않습니다.')
    manifest = dict(id=key, repo=repo, revision=sha, files=files)
    token = hashlib.sha256(json.dumps([revision, manifest], sort_keys=True).encode()).hexdigest()
    return manifest, token


@_public
def plan(root, repo, revision):
    manifest, token = _resolve(root, repo, revision)
    files = manifest['files']
    preview = '\n'.join([f"Hugging Face · {repo} @ {manifest['revision']}",
                         *(f"{name} · {files[name]['size']:,} B" for name in (_CONFIG, _WEIGHTS)),
                         '공식 해시 확인 후 이 Mac에만 저장합니다. 서버에 적용하지 않습니다.'])
    return dict(preview=preview, token=token)


def _fetch(folder, url, name, item):
    remaining, expected = item['size'], item['digest']
    # Non-LFS blobId hashes the canonical Git object, not the raw file.
    digest = hashlib.sha256() if len(expected) == 64 else hashlib.sha1(f'blob {remaining}\0'.encode())
    path = folder / name
    with _response(f'{url}/{name}') as response, path.open('xb') as dest:
        while remaining:
            chunk = response.read(min(1024 * 1024, remaining))
            _check(chunk, 'LoRA 다운로드가 중단되었습니다.')
            digest.update(chunk)
            dest.write(chunk)
            remaining -= len(chunk)
        _check(not response.read(1) and digest.hexdigest() == expected, 'LoRA 크기 또는 공식 해시가 일치하지 않습니다.')
    path.chmod(0o400)
    return path


def _weights(path):
    with path.open('rb') as src:
        length = int.from_bytes(src.read(8), 'little')
        payload = path.stat().st_size - 8 - length
        _check(0 < length <= _JSON_LIMIT and payload > 0)
        header = _object(src.read(length))
    # Inspect only the safetensors header. Never import model code or unpickle data.
    metadata = header.pop('__metadata__', {})
    _check(isinstance(metadata, dict) and all(isinstance(v, str) for v in metadata.values()))
    widths = {'BOOL': 1, 'U8': 1, 'I8': 1, 'F8_E4M3': 1, 'F8_E5M2': 1,
              'F16': 2, 'BF16': 2, 'I16': 2, 'U16': 2, 'I32': 4, 'U32': 4,
              'F32': 4, 'F64': 8, 'I64': 8, 'U64': 8}
    spans = []
    pair = False
    for name, tensor in header.items():
        _check(isinstance(tensor, dict))
        offsets = tensor.get('data_offsets')
        _check(isinstance(offsets, list) and len(offsets) == 2 and all(type(n) is int for n in offsets))
        start, end = offsets
        _check(0 <= start <= end <= payload)
        dtype, shape = tensor.get('dtype'), tensor.get('shape')
        _check(isinstance(dtype, str) and dtype in widths and isinstance(shape, list))
        size = widths[dtype]
        for dim in shape:
            _check(type(dim) is int and 0 <= dim <= _LIMIT)
            size *= dim
            _check(size <= _LIMIT)
        _check(end - start == size)
        spans.append((start, end))
        if '.lora_A.' in name or '.lora_embedding_A' in name:
            other = name.replace('lora_A.', 'lora_B.').replace('lora_embedding_A', 'lora_embedding_B')
            _check(size and len(shape) >= 2 and other in header)
            pair = True
    cursor = 0
    for start, end in sorted(spans):
        _check(start == cursor)
        cursor = end
    _check(pair and cursor == payload, 'PEFT LoRA 가중치를 확인할 수 없습니다.')


@_public
def download(root, repo, revision, token, group=DEFAULT_GROUP):
    group_folder(root, group)
    _check(_hex(token, 64), '다운로드를 먼저 미리 보세요.')
    manifest, expected = _resolve(root, repo, revision)
    _check(token == expected, '다운로드 정보가 변경되었습니다. 다시 미리 보세요.')
    folder = _folder(root)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    url = f"{_HUB}/{repo}/resolve/{manifest['revision']}"
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        stage = Path(tmp)
        config = _fetch(stage, url, _CONFIG, manifest['files'][_CONFIG])
        _check(_object(config.read_bytes()).get('peft_type') == 'LORA', 'PEFT LoRA 설정이 아닙니다.')
        _weights(_fetch(stage, url, _WEIGHTS, manifest['files'][_WEIGHTS]))
        manifest.update(scale=1.0, enabled=False, linked=group == DEFAULT_GROUP)
        (stage / 'preset.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
        stage.rename(folder / manifest['id'])


def _settings(scale, enabled):
    _check(type(scale) in (int, float) and 0 <= scale <= 2 and type(enabled) is bool,
           '배율은 0~2, 선택 값은 켜기 또는 끄기여야 합니다.')


def _presets(root, group):
    model = group_folder(root, group)
    folder = _folder(root)
    presets = model / 'presets'
    if group != DEFAULT_GROUP:
        _check(not presets.is_symlink(), '프리셋 폴더 링크를 확인하세요.')
    if not folder.exists():
        return
    for path in sorted(folder.iterdir()):
        if not _hex(path.name, 64):
            continue
        preset = path / 'preset.json'
        _check(not path.is_symlink() and path.is_dir() and not preset.is_symlink() and preset.is_file())
        info = preset.stat()
        _check(info.st_nlink == 1 and info.st_size <= 8192)
        data = _object(preset.read_bytes())
        _repo(data.get('repo'))
        _check(_hex(data.get('revision'), 40) and data.get('id') == path.name == _identity(data['repo'], data['revision']))
        _settings(data.get('scale'), data.get('enabled'))
        files = data.get('files')
        _check(isinstance(files, dict) and set(files) == {_CONFIG, _WEIGHTS})
        total = 0
        for name, item in files.items():
            src = path / name
            _check(isinstance(item, dict) and not src.is_symlink() and src.is_file())
            size = _size(item.get('size'))
            info = src.stat()
            _check(info.st_nlink == 1 and info.st_size == size, 'LoRA 원본 링크와 크기를 확인하세요.')
            total += size
        # Original downloads predate groups and belong to Qwen4. Other groups
        # store only their own overrides; the immutable weights stay shared.
        if group != DEFAULT_GROUP:
            preset = presets / path.name / 'preset.json'
            _check(not preset.parent.is_symlink() and not preset.is_symlink())
            data.update(scale=1.0, enabled=False, linked=preset.exists())
            if data['linked']:
                info = preset.stat()
                _check(preset.is_file() and info.st_nlink == 1 and info.st_size <= 8192)
                settings = _object(preset.read_bytes())
                _settings(settings.get('scale'), settings.get('enabled'))
                data.update(scale=settings['scale'], enabled=settings['enabled'])
        _check(not (preset.parent / 'adapter_config.scaled.json').is_symlink())
        _check(type(data.get('linked', True)) is bool)
        yield preset, data, _size(total)


@_public
def adapters(root, group=DEFAULT_GROUP):
    return [dict(id=data['id'], repo=data['repo'], revision=data['revision'], bytes=size,
                 scale=data['scale'], enabled=data['enabled'], linked=data.get('linked', True))
            for _, data, size in _presets(root, group)]


def _scaled_config(folder, scale):
    # Materialize a usable PEFT override without touching either downloaded file.
    config = _object((folder / _CONFIG).read_bytes())
    _check(config.get('peft_type') == 'LORA')
    def scaled(alpha):
        _check(type(alpha) in (int, float) and 0 <= alpha <= 1e9, 'LoRA alpha 값을 확인하세요.')
        return alpha * scale
    config['lora_alpha'] = scaled(config.get('lora_alpha', 8))
    if config.get('alpha_pattern'):
        _check(isinstance(config['alpha_pattern'], dict))
        config['alpha_pattern'] = {key: scaled(value) for key, value in config['alpha_pattern'].items()}
    return json.dumps(config, indent=2, allow_nan=False)


@_public
def edit(root, id, scale, enabled, group=DEFAULT_GROUP):
    _settings(scale, enabled)
    records = list(_presets(root, group))
    selected = next((row for row in records if row[1]['id'] == id), None)
    _check(selected, '저장된 LoRA를 선택하세요.')
    override = _scaled_config(_folder(root) / id, scale)
    selected[1]['linked'] = True
    selected[0].parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    changes = [row for row in records if enabled and row[1]['enabled'] and row is not selected]
    # Deselect first so an interrupted edit cannot activate two candidates.
    for path, data, _ in changes + [selected]:
        data['enabled'] = enabled and data['id'] == id
        if data['id'] == id:
            data['scale'] = scale
        with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
            if data['id'] == id:
                config = Path(tmp) / 'adapter_config.scaled.json'
                config.write_text(override, encoding='utf-8')
                config.replace(path.parent / config.name)
            updated = Path(tmp) / 'preset.json'
            settings = data if group == DEFAULT_GROUP else dict(scale=data['scale'], enabled=data['enabled'])
            updated.write_text(json.dumps(settings, indent=2), encoding='utf-8')
            updated.replace(path)
