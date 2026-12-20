import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from samples import header
from test_decoder import HERE, audio
from test_scene import pack


def six_channels():
    cfg = pack('00001101 00011 001 00 00 000110 00000 000 00101 0 '
               '0101 0 000000 000000 000000 10 000000 000000 0')
    stream = bytearray(b'\xc0\x01\xa5'+header(1,len(cfg))+cfg)
    for number in range(8):
        independent = number%4==0
        # Long sine window, no prediction, reset arithmetic history.
        side = '000' if independent else '0001'
        silent = '00 01100100 000 000000 '+side+'0'
        # One band with bin 1 active (35.15625 Hz at 48 kHz).
        sub = '10100000 000 000001 '+side+'0110001 0'
        frame = pack(str(int(independent))+silent*3+sub+silent*2)
        stream.extend(header(2,len(frame))+frame)
    return stream


class LfeTests(unittest.TestCase):
    def test_sub_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'sub.mhas'
            path.write_bytes(six_channels())
            cmd = [HERE/'mpegh3ddc',path,'--cicp','6']
            results = []
            for name,mode in [('native','--native'),('ref','--render-core')]:
                out = root/name
                report = json.loads(subprocess.check_output(cmd+[mode,'-o',out]))
                if name=='native':
                    self.assertEqual(report['lfe_frames'],8)
                raw = (out/'bed.pcm').read_bytes().split(b'\n',1)[1]
                results.append(np.frombuffer(raw,'<f4').reshape(8192,6))
                mix = audio(out/'core-mix.wav')
                self.assertTrue(mix[:,3].any())
                self.assertFalse(mix[:,[0,1,2,4,5]].any())
            self.assertGreater(np.max(abs(results[1])),1e-5)
            np.testing.assert_allclose(*results,atol=1e-7,rtol=1e-5)
            for layout,width in [(2,2),(19,12),(13,24)]:
                target = root/f'{layout}.wav'
                subprocess.check_output([sys.executable,HERE/'rerender.py',root/'native',
                                         '--cicp',str(layout),'-o',target])
                mixed = audio(target)
                self.assertEqual(mixed.shape,(8192,width,3))
                active = np.flatnonzero(mixed.any(axis=(0,2))).tolist()
                self.assertEqual(active,{2:[],19:[3],13:[3,9]}[layout])
                if layout==13:
                    from objects import pcm24
                    expected = pcm24(results[0][:,3].astype(float)/np.sqrt(2))
                    for index in (3,9):
                        self.assertEqual(mixed[:,index].tobytes(),expected)
