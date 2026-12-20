import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from core import Scanner, frame_prefix
from ltpf import pitch
from native import Channel
from samples import header
from test_decoder import HERE, SUITE
from test_scene import pack
from transport import Bits, packet_spans, probe


def pitch_stream(rate_index=3):
    source = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    data = source.read_bytes()
    scanner = Scanner(probe(source)['configs'][1])
    channel = Channel()
    sequence = iter([None,(0,0),(0,0),None,(17,1),(17,1),(136,2),
                     (259,3),(260,3),(511,2),(511,2),None,None])
    result = bytearray()
    for kind,label,a,b in packet_spans(data):
        if kind!=2:
            result.extend(data[a-2:b])
            continue
        setting = next(sequence,False)
        if setting is False:
            break
        bits = Bits(data[a:b])
        info,_ = frame_prefix(bits,scanner.elements,scanner.decoder)
        pos = bits.pos
        channel.decode(bits,info)
        raw = ''.join(f'{x:08b}' for x in bits.data)[:bits.pos]
        if setting:
            raw = raw[:pos]+f'1{setting[0]:09b}{setting[1]:02b}'+raw[pos+1:]
        block = pack(raw+'0')
        result.extend(header(2,len(block))+block)
    start = next(a for kind,_,a,_ in packet_spans(result) if kind==1)
    result[start+1] = (rate_index<<3) | (result[start+1]&7)
    return result


class LongTermTests(unittest.TestCase):
    def test_pitch(self):
        for rate,initial,last in [(48000,128,822),(44100,118,762)]:
            values = [i+f/2 for i,f in (pitch(rate,k) for k in range(512))]
            self.assertEqual(values[0],initial)
            self.assertEqual(values[-1],last)
            self.assertEqual(set(np.diff(values)),{.5,1,2})

    def test_reference(self):
        for rate_index in (3,4):
            with self.subTest(rate_index=rate_index):
                self.compare(rate_index)

    def compare(self,rate_index):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'pitch.mhas'
            path.write_bytes(pitch_stream(rate_index))
            pcm = []
            for mode in ['--native','--render-core']:
                out = root/mode
                report = json.loads(subprocess.check_output([HERE/'mpegh3ddc',path,mode,'-o',out]))
                if mode=='--native':
                    self.assertEqual(report['ltpf_channel_frames'],9)
                pcm.append(np.frombuffer((out/'bed.pcm').read_bytes().split(b'\n',1)[1],'<f4'))
            x,y = pcm
            error = abs(x-y).reshape(-1,1024)
            self.assertEqual(error.shape,(13,1024))
            steady = np.ones_like(error,dtype=bool)
            steady[6:10,512:640] = False
            self.assertLess(error[steady].max(),5e-6)
            self.assertLess(error[~steady].max(),1.2e-5)
            snr = 20*np.log10(np.linalg.norm(y)/np.linalg.norm(x-y))
            self.assertGreater(snr,115)
