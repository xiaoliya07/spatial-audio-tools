import subprocess
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np
from native import decode_frames
from test_decoder import HERE
from test_stereo import stereo_stream
from test_prediction import parameters
from quantization import NoiseFill
from transport import probe


class StereoFillTests(unittest.TestCase):
    def test_reference(self):
        for mask in (0,1,2,3):
            with self.subTest(mask=mask),tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                path = root/'filled.mhas'
                def real(n,f):
                    return parameters(n,f,False,False,True)
                path.write_bytes(stereo_stream(mask,prediction=real,
                    noise=lambda n:(176,(1,5,13,22,31,0)[n%6])))
                cfg = probe(path)['configs'][1]
                actual = np.concatenate(list(decode_frames(path,cfg)))
                backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
                subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                                f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
                reference = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
                plain = root/'plain.mhas'
                plain.write_bytes(stereo_stream(mask,prediction=real,noise=lambda n:(176,0)))
                baseline = np.concatenate(list(decode_frames(plain,cfg)))
                self.assertGreater(abs(baseline-actual).max(),.001)
                self.assertEqual(actual.shape,(12288,2))
                for channel in range(2):
                    x,y = actual[:,channel],reference[channel::2]
                    self.assertGreater(20*np.log10(np.linalg.norm(y)/np.linalg.norm(x-y)),115)
                if mask==3:
                    report = json.loads(subprocess.check_output(
                        [HERE/'mpegh3ddc',path,'--native','-o',root/'out']))
                    self.assertEqual(report['stereo_fill_frames'],10)
                    self.assertEqual(report['predicted_pairs'],12)
                np.testing.assert_allclose(actual.ravel(),reference,atol=4e-6,rtol=1e-6)

    def test_energy(self):
        history = np.array([1.,-2.,1.,-2.])
        silence = np.zeros(4)
        np.testing.assert_array_equal(NoiseFill.stereo_band(silence,silence),silence)
        filled = NoiseFill.stereo_band(silence,history)
        np.testing.assert_allclose(filled,history/np.sqrt(2.5))
        mixed = NoiseFill.stereo_band(np.full(4,.125),history)
        self.assertAlmostEqual(mixed@mixed,4)
        self.assertFalse(np.allclose(mixed,filled))

    def test_incompatible_prediction(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/'bad.mhas'
            path.write_bytes(stereo_stream(3,noise=lambda n:(0,5),
                prediction=lambda n,f:parameters(n,f,True,True,False)))
            with self.assertRaisesRegex(ValueError,'requires real prediction'):
                list(decode_frames(path,probe(path)['configs'][1]))
