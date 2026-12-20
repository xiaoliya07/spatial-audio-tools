import json
import subprocess
import tempfile
import unittest
from pathlib import Path
import numpy as np

from native import decode_frames
from quantization import NoiseFill
from samples import header
from scalefactors import boundaries
from test_decoder import HERE, SUITE
from test_scene import pack
from test_tns import with_tns
from transport import packet_spans, probe


def noisy(data):
    output = bytearray()
    counter = 0
    for kind,label,start,end in packet_spans(data):
        payload = data[start:end]
        if kind==1:
            # Single mono SCE with the noise_filling configuration bit set.
            payload = bytearray(payload)
            payload[6] |= 0x40
        elif kind==2:
            text = ''.join(f'{x:08b}' for x in payload)
            parameter = (0,176,0,211,141)[counter%5]
            payload = pack(text[:11]+f'{parameter:08b}'+text[11:])
            counter += 1
        if kind==6:
            output.extend(b'\xc0\x01\xa5')
        else:
            output.extend(header(kind,len(payload))+payload)
    return output


class NoiseTests(unittest.TestCase):
    def test_reference(self):
        mono = SUITE/'inp/sine_1khz_000_cicp1.mhas'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root/'noise.mhas'
            src.write_bytes(noisy(with_tns(mono)))
            cfg = probe(src)['configs'][1]
            self.assertTrue(cfg['elements'][0]['noise_filling'])
            backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
            subprocess.run([backend,f'-ifile:{src}',f'-ofile:{root}/mix.wav',
                            f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
            ref = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
            result = np.concatenate(list(decode_frames(src,cfg))).ravel()
            plain = root/'tns.mhas'
            plain.write_bytes(with_tns(mono))
            baseline = np.concatenate(list(decode_frames(plain,probe(plain)['configs'][1]))).ravel()
            self.assertGreater(np.max(np.abs(result-baseline)),1e-5)
            report = json.loads(subprocess.check_output(
                [HERE/'mpegh3ddc',src,'--native','-o',root/'native']))
            self.assertEqual(report['tns_channel_frames'],12)
            self.assertEqual(report['noise_channel_frames'],12)
            clipped = np.count_nonzero((result < -1) | (result >= 1))
            self.assertGreater(clipped,0)
            self.assertEqual(report['core_clipped_values'],clipped)
            self.assertEqual(result.size,12288)
            np.testing.assert_allclose(result,ref,atol=4e-6,rtol=1e-6)

    def test_grouped_short(self):
        side = ([2,6],boundaries(True),6,[100]*12)
        x = np.zeros((8,128),np.float32)
        x[1,21] = 1
        NoiseFill().apply(x.ravel(),side,5*32+20,2)
        self.assertFalse(x[:,:20].any())
        self.assertFalse(x[:,28:].any())
        self.assertEqual(x[1,21],1)
        np.testing.assert_allclose(abs(x[0,20:28]),.125)
        np.testing.assert_allclose(abs(x[2:,20:28]),.25)
