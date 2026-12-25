import json
import subprocess
import tempfile
import unittest
from pathlib import Path
import numpy as np
from core import frame_prefix
from native import Channel, decode_frames
from fdp import Predictor, WIDTH, weights
from scalefactors import boundaries
from samples import header
from test_decoder import HERE, SUITE
from test_scene import pack
from transport import Bits, packet_spans, probe


def predicted_stream(index,rate_index):
    path = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    raw = path.read_bytes()
    elements = probe(path)['configs'][1]['elements']
    channel = Channel()
    stream = bytearray()
    n = 0
    for kind,_,start,end in packet_spans(raw):
        if kind!=2:
            stream.extend(raw[start-2:end])
            continue
        bits = Bits(raw[start:end])
        fields,_ = frame_prefix(bits,elements,None)
        pos = bits.pos+1
        channel.decode(bits,fields)
        data = ''.join(format(v,'08b') for v in bits.data)[:bits.pos]
        if not fields['independent'] and fields['sequence']!=2 and n not in (9,10):
            spacing = index if index is not None else (n*17)%256
            data = data[:pos]+f'1{spacing:08b}'+data[pos+1:]
        frame = pack(data+'0')
        stream.extend(header(2,len(frame))+frame)
        n += 1
        if n==32:
            break
    start = next(a for k,_,a,b in packet_spans(stream) if k==1)
    stream[start+1] = rate_index*8+(stream[start+1]&7)
    return stream


class PredictionTests(unittest.TestCase):
    def test_against_backend(self):
        source = SUITE/'inp/sine_1khz_000_cicp1.mhas'
        baseline = decode_frames(source,probe(source)['configs'][1])
        plain = np.concatenate([x for _,x in zip(range(32),baseline)]).ravel()
        for index,rate in ((0,3),(55,3),(255,3),(None,3),(None,4)):
            with self.subTest(index=index,rate=rate), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                path = root/'pitch.mhas'
                path.write_bytes(predicted_stream(index,rate))
                results = []
                for mode in ('--native','--render-core'):
                    folder = root/mode
                    report = json.loads(subprocess.check_output(
                        [HERE/'mpegh3ddc',path,mode,'-o',folder]))
                    if mode=='--native':
                        self.assertGreater(report['fdp_channel_frames'],20)
                    results.append(np.frombuffer((folder/'bed.pcm').read_bytes().split(b'\n',1)[1],'<f4'))
                x,y = results
                self.assertGreater(np.max(abs(x-plain)),.1)
                self.assertGreater(20*np.log10(np.linalg.norm(y)/np.linalg.norm(x-y)),120)
                np.testing.assert_allclose(x,y,atol=5e-6)

    def test_all_harmonic_regions(self):
        for i in range(256):
            _,second = weights(i)
            step = round(894*256/(298-i))
            positions = np.arange(WIDTH)*256+128
            centres = np.arange(1,46)*step
            expected = np.min(abs(positions[:,None]-centres),axis=1)<384
            np.testing.assert_array_equal(second!=0,expected)

    def test_history(self):
        decoder = Predictor()
        side = ([1],boundaries(False),21,[183]*21)
        codes = np.zeros(1024,dtype=int)
        codes[2:4] = [181,-181]
        lines = np.zeros(1024)
        decoder.restore(lines,codes,side,dict(independent=True,sequence=0))
        np.testing.assert_array_equal(decoder.recent[2:4],[31775,-31775])
        self.assertFalse(lines.any())
        decoder.restore(lines,codes,side,dict(independent=False,sequence=0,fdp_spacing=0))
        self.assertTrue(lines.any())
        self.assertFalse(lines[132:].any())
        decoder.restore(lines,codes,side,dict(independent=False,sequence=2))
        self.assertFalse(decoder.recent.any() or decoder.older.any())
        decoder.restore(lines,codes,side,dict(independent=False,sequence=0))
        decoder.restore(lines,codes,([1],boundaries(False),0,[]),dict(independent=True,sequence=0))
        self.assertFalse(decoder.recent.any() or decoder.older.any())
