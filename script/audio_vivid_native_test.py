#!/usr/bin/env python3
"""Verify real AVS3 PCM, speaker routing, transport demux and damaged input."""
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent.parent
helper = Path(sys.argv[1]) if len(sys.argv) > 1 else root / 'build/Spatial Audio Tools.app/Contents/Resources/AudioVivid/vivid'
source = root / 'Tests/Fixtures/AudioVivid/speakers.av3a'
order = ['L', 'R', 'C', 'LFE', 'Ls', 'Rs', 'Ltf', 'Rtf', 'Ltr', 'Rtr']


def run(*args, good=True):
    result = subprocess.run([str(helper), *map(str, args)], capture_output=True)
    assert (result.returncode == 0) == good, result.stderr.decode(errors='replace')
    return result


def transport(data, packet_size=188):
    packets = []
    # Put complete frames in PES packets, exercising boundaries across TS packets
    # and PES length limits (adaptation stuffing must never become audio bytes).
    frame_size = 1536
    continuity = 0
    for frame in range(0, len(data), frame_size):
        payload = data[frame:frame + frame_size]
        pes = b'\x00\x00\x01\xbd' + struct.pack('>H', len(payload) + 3) + b'\x80\x00\x00' + payload
        first = True
        while pes:
            block, pes = pes[:184], pes[184:]
            header = bytes([0x47, 0x41 if first else 0x01, 0x01, (0x10 if len(block) == 184 else 0x30) | continuity])
            stuffing = b'' if len(block) == 184 else bytes([183-len(block)]) + (b'\x00' + b'\xff' * (182-len(block)) if len(block) < 183 else b'')
            packet = header + stuffing + block
            assert len(packet) == 188
            packets.append((b'\x00' * 4 if packet_size == 192 else b'') + packet + (b'\x00' * 16 if packet_size == 204 else b''))
            continuity = (continuity + 1) & 15
            first = False
    return b''.join(packets)


with tempfile.TemporaryDirectory(prefix='AudioVividNative-') as work:
    work = Path(work)
    info = json.loads(run('probe', source).stdout)
    assert info['channels'] == 10 and info['sampleRate'] == 48000 and info['frames'] == 47
    assert info['channelOrder'].split(',') == order
    assert abs(info['duration'] - 48128/48000) < 1e-8
    first = json.loads(run('inspect', source).stdout)
    assert first['frames'] == 1 and first['channelOrder'] == info['channelOrder']
    streamed = run('stream', source, ','.join(order))
    diagnostics = streamed.stderr.decode()
    assert '[INFO] source rate=48000 channels=10' in diagnostics
    assert 'target channels=10' in diagnostics and 'frames=24' in diagnostics
    assert 'decoded frames=47 pcm_frames=48128 pcm_bytes=1925120' in diagnostics
    stream = streamed.stdout
    assert struct.unpack('<II', stream[:8]) == (48000, 10)
    pcm = stream[8:]
    assert len(pcm) == 48128 * 10 * 4
    samples = struct.unpack(f'<{len(pcm)//4}f', pcm)
    frequencies = [200, 300, 400, 60, 600, 700, 800, 900, 1000, 1100]
    for channel in range(10):
        values = samples[4800*10+channel:16800*10:10]
        scores = [abs(sum(x * complex(math.cos(2*math.pi*hz*i/48000), math.sin(2*math.pi*hz*i/48000)) for i, x in enumerate(values))) for hz in frequencies]
        assert scores.index(max(scores)) == channel, f'Speaker order changed at {channel}'
        assert max(scores) > 500
    wav = work / 'decoded.wav'
    diagnostics = run('decode', source, ','.join(order), wav).stderr.decode()
    assert 'WAV finalized container=RIFF' in diagnostics
    data = wav.read_bytes()
    assert data[:4] == b'RIFF' and struct.unpack_from('<I', data, 4)[0] == len(data) - 8
    cursor = 12
    while data[cursor:cursor + 4] != b'data':
        size = struct.unpack_from('<I', data, cursor + 4)[0]
        cursor += 8 + size + (size & 1)
        assert cursor + 8 <= len(data), 'Missing WAV data chunk'
    assert struct.unpack_from('<I', data, cursor + 4)[0] == len(pcm)
    assert data[cursor + 8:] == pcm
    for layout in [order[:6], order[:8], ['C'], ['L', 'R']]:
        decoded = run('stream', source, ','.join(layout)).stdout
        assert struct.unpack('<II', decoded[:8]) == (48000, len(layout))
        assert len(decoded[8:]) == 48128 * len(layout) * 4
        values = struct.unpack(f'<{len(decoded[8:])//4}f', decoded[8:])
        for channel in range(len(layout)):
            assert any(values[channel::len(layout)]), f'Padded silent output at {layout[channel]}'
    # Reject both bigger layouts and equal-sized layouts with different speakers.
    for layout in [order[:6] + ['Lrs', 'Rrs'],
                   order[:6] + ['Ltm', 'Rtm'],
                   order[:6] + ['Lrs', 'Rrs'] + order[6:],
                   ['L','R','C','LFE','Ls','Rs','Lrs','Rrs','Lw','Rw','Ltf','Rtf','Ltm','Rtm','Ltr','Rtr']]:
        assert b'silent channel padding is unsupported' in run('stream', source, ','.join(layout), good=False).stderr
        rejected = work / 'padded.wav'
        run('decode', source, ','.join(layout), rejected, good=False)
        assert not rejected.exists(), 'Rejected layout created an output WAV'
    for size in [188, 192, 204]:
        ts = work / f'transport-{size}.ts'
        ts.write_bytes(transport(source.read_bytes(), size))
        assert json.loads(run('probe', ts).stdout) == info
        assert json.loads(run('inspect', ts).stdout) == first
        extracted = work / f'extracted-{size}.av3a'
        run('extract', ts, extracted)
        assert extracted.read_bytes() == source.read_bytes()
        assert run('stream', ts, ','.join(order)).stdout == stream
    bad = work / 'damaged.av3a'
    data = bytearray(source.read_bytes()); data[20] ^= 1; bad.write_bytes(data)
    assert b'CRC mismatch' in run('probe', bad, good=False).stderr
    bad.write_bytes(source.read_bytes()[:-1])
    run('decode', bad, ','.join(order), work / 'partial.wav', good=False)
    bad.write_bytes(bytes([0xff,0xf2,0x02]) + source.read_bytes()[3:])  # object profile
    assert b'object/HOA' in run('stream', bad, ','.join(order), good=False).stderr
    run('stream', source, 'L,L', good=False)
    run('stream', source, 'bogus', good=False)
print('PASS Audio Vivid: real 5.1.4 frequencies/order, float stream/WAV, mono/stereo/5.1/5.1.2 routing, silent padding rejection, TS/M2TS/204 extraction, CRC, truncation and unsupported profiles')
