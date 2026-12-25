#!/usr/bin/env python3
"""Exercise the production WAV writer at RIFF and 64-bit boundaries using sparse files."""
from pathlib import Path
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix='AudioVividRF64-') as temporary:
    work = Path(temporary)
    subprocess.run(['xcrun', 'clang', '-std=c11', '-Wall', '-Wextra', '-Werror',
                    '-I', str(root / 'EngineSources/Sources/AudioVivid'),
                    str(root / 'Tests/AudioVividWAVSmoke.c'), '-o', str(work / 'writer')], check=True)
    subprocess.run([str(work / 'writer'), str(work)], check=True)
    files = sorted(work.glob('*.wav'))
    assert len(files) == 5
    for index, file in enumerate(files):
        with file.open('rb') as reader:
            header = reader.read(80)
        size = file.stat().st_size
        data_bytes = size - 80
        assert header[8:12] == b'WAVE' and header[48:52] == b'fmt ' and header[72:76] == b'data'
        assert struct.unpack_from('<HHIIHH', header, 56) == (3, 1, 48000, 192000, 4, 32)
        if index < 2:
            assert header[:4] == b'RIFF' and header[12:16] == b'JUNK'
            assert struct.unpack_from('<I', header, 4)[0] == size - 8
            assert struct.unpack_from('<I', header, 76)[0] == data_bytes
        else:
            assert header[:4] == b'RF64' and header[12:16] == b'ds64'
            assert struct.unpack_from('<I', header, 4)[0] == 0xffffffff
            assert struct.unpack_from('<I', header, 76)[0] == 0xffffffff
            assert struct.unpack_from('<IQQQI', header, 16) == (28, size - 8, data_bytes, data_bytes // 4, 0)
    subprocess.run(['xcrun', 'swiftc', str(root / 'Tests/AudioVividRF64ReaderSmoke.swift'),
                    '-o', str(work / 'reader')], check=True)
    subprocess.run([str(work / 'reader'), *map(str, files)], check=True)
print('PASS sparse RIFF/RF64 boundary headers, >32-bit sample counts, Core Audio beginning/end reads, invalid sizes and seek failure')
