"""Exercise kernel changes without altering quantized coefficients."""
import os
import ctypes as c
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from core import frame_prefix
from native import Channel, decode_frames
from test_decoder import HERE, SUITE
from transport import Bits, packet_spans, probe


def fixture(flags,previous=0):
    path = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    data = bytearray(path.read_bytes())
    elements = probe(path)['configs'][1]['elements']
    ch = Channel()
    end = 0
    frames = iter(flags)
    for kind,_,a,b in packet_spans(data):
        if kind!=2:
            continue
        flag = next(frames,None)
        if flag is None:
            return data[:end]
        bits = Bits(data[a:b])
        fields,_ = frame_prefix(bits,elements,None)
        # Lower the SCE gain by 24 dB to avoid playback limiter action.
        word = int.from_bytes(data[a:a+2],'big')
        data[a:a+2] = (word-(16<<5)).to_bytes(2,'big')
        pos = bits.pos
        ch.decode(bits,fields)
        assert fields['global_gain']>=16 and (word>>5)&255==fields['global_gain']
        assert 'ltpf' not in fields and 'fdp_spacing' not in fields
        pos += 1 + int(not fields['independent'] and fields['sequence']!=2)
        if fields['independent']:
            data[a+pos//8] |= previous << (7-pos%8)
            pos += 1
        data[a+pos//8] |= flag << (7-pos%8)
        end = b
    raise ValueError('fixture too short')


def compare(flags,previous=0):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        path = root/'alias.mhas'
        path.write_bytes(fixture(flags,previous))
        backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
        subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                        f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
        ref = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
        actual = np.concatenate(list(decode_frames(path,probe(path)['configs'][1])))
        return actual.reshape(-1,1024),ref.reshape(-1,1024)


def playback(data):
    """Optional external check against the Fraunhofer playback API."""
    lib = c.CDLL(os.environ['MPEGH_TEST_LIBRARY'])
    lib.mpeghdecoder_init.restype = c.c_void_p
    lib.mpeghdecoder_process.argtypes = [c.c_void_p,c.c_char_p,c.c_uint32,c.c_uint64]
    lib.mpeghdecoder_getSamples.argtypes = [c.c_void_p,c.c_void_p,c.c_uint32,c.c_void_p]
    lib.mpeghdecoder_destroy.argtypes = [c.c_void_p]
    ctx = lib.mpeghdecoder_init(1)
    if not ctx:
        raise RuntimeError('could not initialize mono playback')
    out = np.zeros(24576,dtype=np.int32)
    meta = np.zeros(24,dtype=np.int32)
    start = number = 0
    chunks = []
    try:
        for kind,_,_,end in packet_spans(data):
            if kind!=2:
                continue
            timestamp = round(number*1024e9/48000)
            if lib.mpeghdecoder_process(ctx,bytes(data[start:end]),end-start,timestamp):
                raise ValueError(f'playback failed at frame {number}')
            start = end
            number += 1
            while not lib.mpeghdecoder_getSamples(ctx,out.ctypes.data,len(out),meta.ctypes.data):
                if tuple(meta[:3])!=(1024,1,48000):
                    raise ValueError('unexpected playback format')
                chunks.append(out[:1024].copy())
    finally:
        lib.mpeghdecoder_destroy(ctx)
    return np.concatenate(chunks)/2**31


class AliasTests(unittest.TestCase):
    def test_series(self):
        from synthesis import imdct
        for n in (128,1024):
            x = np.random.default_rng(5).normal(size=n)
            t = (np.arange(2*n)+.5+n/2)[:,None]*np.pi/n
            for kernel,(function,shift) in enumerate(((np.cos,.5),(np.sin,1),(np.cos,0),(np.sin,.5))):
                expected = function(t*(np.arange(n)+shift))@x/n
                np.testing.assert_allclose(imdct(x,kernel),expected,atol=1e-12)

    def test_long_changes_and_constant_short(self):
        for flags,previous in (([0]*4+[1,1,0,0]*4,0),([1]*20,1)):
            actual,reference = compare(flags,previous)
            np.testing.assert_allclose(actual,reference,atol=2e-7)

    @unittest.skipUnless(os.getenv('MPEGH_TEST_LIBRARY'),'optional playback library')
    def test_short_transitions(self):
        for flags in ([0]*20,[1]*20,[1,0]*10,[0,1]*10,[1,1,0,0]*5):
            with self.subTest(flags=flags),tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp)/'switch.mhas'
                data = fixture(flags)
                path.write_bytes(data)
                actual = np.concatenate(list(decode_frames(path,probe(path)['configs'][1]))).ravel()
                # The streaming API buffers the final frame until flush.
                reference = playback(data)
                self.assertEqual(len(reference),19*1024)
                np.testing.assert_allclose(actual[:len(reference)],reference,atol=2e-5)
