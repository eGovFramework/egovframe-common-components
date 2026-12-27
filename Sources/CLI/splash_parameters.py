"""Bounded GGUF directory validation and parameter counts for Splash target tensors."""
import codecs
import json
import math
from pathlib import Path
import stat
import struct


ROOT = Path.home() / 'Library/Application Support/Splash/models/.resolved'
MAX_HEADER = 32 << 20


# GGML storage type -> (elements per block, bytes per block), including block scales.
_BLOCKS = {
    0: (1, 4), 1: (1, 2), 2: (32, 18), 3: (32, 20),  # F32, F16, Q4_0, Q4_1
    6: (32, 22), 7: (32, 24), 8: (32, 34), 9: (32, 36),  # Q5, Q8
    10: (256, 84), 11: (256, 110), 12: (256, 144), 13: (256, 176), 14: (256, 210), 15: (256, 292),  # K
    16: (256, 66), 17: (256, 74), 18: (256, 98), 19: (256, 50), 20: (32, 18),  # IQ
    21: (256, 110), 22: (256, 82), 23: (256, 136), 29: (256, 56),
    24: (1, 1), 25: (1, 2), 26: (1, 4), 27: (1, 8), 28: (1, 8), 30: (1, 2),  # integers, F64, BF16
    34: (256, 54), 35: (256, 66), 39: (32, 17), 40: (64, 36), 41: (128, 18),  # TQ, MXFP4, NVFP4, Q1_0
}


def gguf_parameters(file, size):
    """Walk v2/v3 metadata and tensor descriptors; check extents without reading weights."""
    limit = min(size, MAX_HEADER)
    position = 0

    def read(length):
        nonlocal position
        position += length
        if position > limit:
            raise ValueError('oversized GGUF header')
        data = file.read(length)
        if len(data) != length:
            raise ValueError('truncated GGUF header')
        return data

    def skip(length):
        nonlocal position
        position += length
        if position > limit:
            raise ValueError('oversized GGUF field')
        file.seek(length, 1)

    def unpack(fmt):
        fmt = order + fmt
        return struct.unpack(fmt, read(struct.calcsize(fmt)))

    def name(maximum, seen):
        length, = unpack('Q')
        if not 0 < length <= maximum:
            raise ValueError('invalid GGUF name length')
        value = read(length).decode('utf-8')
        if '\0' in value or value in seen:
            raise ValueError('invalid GGUF name')
        seen.add(value)
        return value

    def validate_string():
        length, = unpack('Q')
        chunk = 64 << 10
        if length <= chunk:
            read(length).decode('utf-8')
            return
        if length > limit - position:
            raise ValueError('oversized GGUF field')
        # A code point can span chunks, but never two vocabulary entries.
        decoder = codecs.getincrementaldecoder('utf-8')()
        while length > chunk:
            decoder.decode(read(chunk))
            length -= chunk
        decoder.decode(read(length), final=True)

    header = read(24)
    order = '>' if header[4] == 0 else '<'
    magic, version, tensors, fields = struct.unpack(order + '4sIQQ', header)
    if magic != b'GGUF' or version not in (2, 3) or not 0 < tensors <= 100000 or fields > 65536:
        raise ValueError('unsupported GGUF')
    widths = (1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8)
    strings = 1000000
    alignment = 32
    seen = set()
    for _ in range(fields):
        key = name(65535, seen)
        kind, = unpack('I')
        if key == 'general.alignment':
            if kind != 4:
                raise ValueError('invalid GGUF alignment type')
            alignment, = unpack('I')
            if not alignment or alignment & (alignment - 1):
                raise ValueError('invalid GGUF alignment')
            continue
        count = 1
        if kind == 9:
            kind, count = unpack('IQ')
        if kind == 8:
            strings -= count
            if strings < 0:
                raise ValueError('oversized GGUF vocabulary')
            for _ in range(count):
                validate_string()
        elif kind < len(widths) and widths[kind]:
            skip(count * widths[kind])
        else:
            raise ValueError('unsupported metadata')

    seen.clear()
    total = 0
    spans = []
    for _ in range(tensors):
        name(64, seen)
        rank, = unpack('I')
        if not 1 <= rank <= 4:
            raise ValueError('unsupported tensor')
        shape = unpack('Q' * rank)
        kind, offset = unpack('IQ')
        if not all(shape) or kind not in _BLOCKS or offset % alignment:
            raise ValueError('invalid tensor descriptor')
        block, width = _BLOCKS[kind]
        if shape[0] % block:
            raise ValueError('incomplete tensor block')
        elements = math.prod(shape)
        total += elements
        spans.append((offset, offset + elements // block * width))

    # Offsets are relative to the aligned data section, not the file start.
    available = size - position - (-position % alignment)
    previous = 0
    spans.sort()
    for offset, end in spans:
        if offset < previous or end > available:
            raise ValueError('overlapping or truncated tensor')
        previous = end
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
                    total += gguf_parameters(file, info.st_size)
            if total:
                totals.add(total)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError, struct.error):
            continue
    return totals.pop() if len(totals) == 1 else None
