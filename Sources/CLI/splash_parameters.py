"""Parameter counts from Splash's installed target tensors, never draft or vision weights."""
import json
import math
from pathlib import Path
import stat
import struct


ROOT = Path.home() / 'Library/Application Support/Splash/models/.resolved'
MAX_HEADER = 32 << 20


def _count(file):
    # GGUF v2/v3 little-endian. Skip metadata and never read weight payloads.
    def unpack(fmt):
        if file.tell() > MAX_HEADER:
            raise ValueError('oversized GGUF header')
        return struct.unpack('<' + fmt, file.read(struct.calcsize('<' + fmt)))

    def skip(size):
        if size > MAX_HEADER or file.tell() + size > MAX_HEADER:
            raise ValueError('oversized GGUF field')
        file.seek(size, 1)

    magic, version, tensors, fields = unpack('4sIQQ')
    if magic != b'GGUF' or version not in (2, 3) or not 0 < tensors <= 100000 or fields > 65536:
        raise ValueError('unsupported GGUF')
    widths = (1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8)
    strings = 1000000
    for _ in range(fields):
        skip(unpack('Q')[0])
        kind, = unpack('I')
        count = 1
        if kind == 9:
            kind, count = unpack('IQ')
        if kind == 8:
            strings -= count
            if strings < 0:
                raise ValueError('oversized GGUF vocabulary')
            for _ in range(count):
                skip(unpack('Q')[0])
        elif kind < len(widths) and widths[kind]:
            skip(count * widths[kind])
        else:
            raise ValueError('unsupported metadata')
    total = 0
    for _ in range(tensors):
        skip(unpack('Q')[0])
        rank, = unpack('I')
        if not 1 <= rank <= 4:
            raise ValueError('unsupported tensor')
        shape = unpack('Q' * rank)
        if not all(shape):
            raise ValueError('invalid tensor shape')
        total += math.prod(shape)
        unpack('IQ')  # storage type, offset
    return total


def lookup(model):
    if not ROOT.is_dir():
        return None
    totals = set()
    for manifest in ROOT.glob('*/model.json'):
        try:
            info = manifest.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_size > 1 << 20 or manifest.parent.is_symlink():
                continue
            record = json.loads(manifest.read_bytes())
            if not isinstance(record, dict) or record.get('model') != model or record.get('target_format') != 'gguf':
                continue
            total = 0
            for name, metadata in record['files'].items():
                path = Path(name)
                if path.parent != Path('target') or path.suffix != '.gguf':
                    continue
                target = (manifest.parent / path).resolve(strict=True)
                info = target.stat()
                if not stat.S_ISREG(info.st_mode) or info.st_size != metadata['bytes'] or info.st_mtime_ns != metadata['mtime_ns']:
                    raise ValueError('stale target')
                with target.open('rb') as file:
                    total += _count(file)
            if total:
                totals.add(total)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError, struct.error):
            continue
    return totals.pop() if len(totals) == 1 else None
