import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from core import Scanner,frame_prefix
from native import decode_frames
from samples import header
from scalefactors import boundaries,read_scales
from test_decoder import HERE, SUITE
from test_scene import pack
from tns import parse, apply
from transport import Bits,packet_spans,probe


def with_tns(path):
    data = path.read_bytes()
    scanner = Scanner(probe(path)['configs'][1])
    result = bytearray()
    number = 0
    for kind,label,a,b in packet_spans(data):
        if kind!=2:
            result.extend(data[a-2:b])
            continue
        bits = Bits(data[a:b])
        fields,_ = frame_prefix(bits,scanner.elements,scanner.decoder)
        read_scales(bits,fields)
        if fields['sequence']==2:
            # One short filter on window 5 with two 3-bit coefficients.
            payload = '0000 1 0 1100 010 1 0 001 111 000'
        else:
            # Three coefficients with 4-bit resolution and compressed indices.
            payload = f'01 1 101101 0011 {number%2} 1 001 110 001'
        original = ''.join(f'{x:08b}' for x in bits.data)
        block = pack(original[:2]+'1'+original[3:bits.pos]+payload+original[bits.pos:])
        result.extend(header(2,len(block))+block)
        number += 1
        if number==12:
            break
    return result


class TnsTests(unittest.TestCase):
    def test_reference(self):
        src = SUITE/'inp/sine_1khz_000_cicp1.mhas'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'filtered.mhas'
            path.write_bytes(with_tns(src))
            backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
            subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                            f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
            cfg = probe(path)['configs'][1]
            reference = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
            actual = np.concatenate(list(decode_frames(path,cfg))).ravel()
            self.assertEqual(actual.size,12*1024)
            np.testing.assert_allclose(actual,reference,atol=4e-6,rtol=1e-6)
            plain = next_frames(src,12)
            self.assertGreater(np.max(np.abs(actual-plain)),.01)

    def test_clipping_and_direction(self):
        side = ([1],boundaries(False),46,[])
        for idx,limit in [(3,40),(4,42)]:
            for reverse in [0,1]:
                filters = parse(Bits(pack(f'01 0 101101 0001 {reverse} 0 001')),side,idx)
                f, = filters
                self.assertEqual((f.start,f.stop),(16,side[1][limit-1]))
                lines = np.zeros(1024)
                first = f.stop-1 if reverse else f.start
                lines[first] = 1
                apply(lines,filters)
                step = -1 if reverse else 1
                self.assertAlmostEqual(lines[first+step],-np.sin(np.pi/7))
                self.assertAlmostEqual(lines[first+2*step],np.sin(np.pi/7)**2)
                self.assertFalse(lines[:f.start].any())
                self.assertFalse(lines[f.stop:].any())

    def test_invalid_length(self):
        with self.assertRaisesRegex(ValueError,'band grid'):
            parse(Bits(pack('01 0 111111 0000')),([1],boundaries(False),46,[]),3)


def next_frames(path,count):
    from itertools import islice
    return np.concatenate(list(islice(decode_frames(path,probe(path)['configs'][1]),count))).ravel()
