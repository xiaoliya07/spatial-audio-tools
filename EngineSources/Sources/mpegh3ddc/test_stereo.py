import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from core import Scanner, Unsupported, frame_prefix, preroll
from native import Channel, decode_frames
from samples import header
from scalefactors import groups
from test_decoder import HERE, SUITE
from test_scene import pack
from transport import Bits, packet_spans, probe


def stereo_stream(mask,shared_pitch=False,prediction=None,noise=None):
    source = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    data = source.read_bytes()
    scan = Scanner(probe(source)['configs'][1])
    channel = Channel()
    enabled = int(noise is not None)
    cfg = pack(f'00001101 00011 001 00 00 000010 00000 000 00001 0 0000 0 01 00{enabled}0 0000 0')
    stream = bytearray(b'\xc0\x01\xa5'+header(1,len(cfg))+cfg)
    count = 0
    for kind,_,a,b in packet_spans(data):
        if kind != 2:
            continue
        bits = Bits(data[a:b])
        fields,_ = frame_prefix(bits,scan.elements,scan.decoder)
        window_end = bits.pos
        channel.decode(bits,fields)
        raw = ''.join(f'{v:08b}' for v in bits.data)[:bits.pos]
        window = raw[11:window_end]
        payload = raw[window_end:]
        left = raw[3:11]
        right = format(fields['global_gain']-4,'08b')
        if noise is not None:
            l,r = noise(count)
            left += format(l,'08b')
            right += format(r,'08b')
        mode = mask(count) if callable(mask) else mask
        if mode is None:
            body = '00'+left+window+payload+right+window+payload
        else:
            n = fields['max_sfb']*(len(groups(fields['grouping'])) if 'grouping' in fields else 1)
            flags = ('10'*n)[:n] if mode==1 else ''
            if mode==3:
                flags = prediction(count,fields)
            pitch = '0'
            if shared_pitch:
                pitch = '11 000010001 10'
                payload = payload[1:]
            body = '1'+window+'1'+format(mode,'02b')+flags+pitch+left+payload+right+payload
        frame = pack(raw[0]+'000'+body)
        stream.extend(header(2,len(frame))+frame)
        count += 1
        if count==12:
            break
    return stream


class StereoTests(unittest.TestCase):
    def test_reference(self):
        for mask,shared in [(None,False),(0,False),(1,False),(2,False),(0,True)]:
            with self.subTest(mask=mask,shared=shared), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                path = root/'pair.mhas'
                path.write_bytes(stereo_stream(mask,shared))
                cfg = probe(path)['configs'][1]
                actual = np.concatenate(list(decode_frames(path,cfg)))
                backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
                subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                                f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
                reference = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
                self.assertEqual(actual.shape,(12288,2))
                self.assertGreater(np.max(abs(reference)),.01)
                np.testing.assert_allclose(actual.ravel(),reference,atol=4e-6,rtol=1e-6)

    def test_continuous_extensions(self):
        from transport import config
        cfg = config(pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0000 0'))
        cfg['elements'][:0] = [dict(type='ext',extension=code,fragmented=False)
                               for code in (3,192)]
        scan = Scanner(cfg,b'\xaa')
        private = ''.join(format(v,'08b') for v in b'SONL\x10')
        frame = pack('1 10 00000101 0001 10101010 10 01 0000000000000001 11110000 '
                     '10 00000101 '+private+' 00 01100100 00 0 000000')
        scan.push(Bits(frame))
        self.assertEqual(scan.counts['preroll_units'],1)
        self.assertEqual(scan.counts['sonl'],1)
        self.assertEqual(scan.first['global_gain'],100)

    def test_preroll(self):
        data = pack('0001 10101010 10 01 0000000000000001 11110000')
        self.assertEqual(preroll(Bits(data),b'\xaa'),(1,1))
        with self.assertRaises(Unsupported):
            preroll(Bits(data),b'\xab')
        with self.assertRaises(ValueError):
            preroll(Bits(data[:-1]),b'\xaa')
