import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from synthesis import imdct, slope, Synthesis
from test_decoder import HERE, SUITE, audio


class SynthesisTests(unittest.TestCase):
    def test_cosine_series(self):
        rng = np.random.default_rng(9)
        for n in (128,1024):
            lines = rng.normal(size=n)
            positions = np.arange(2*n)[:,None]+.5+n/2
            basis = np.cos(np.pi/n*positions*(np.arange(n)+.5))
            np.testing.assert_allclose(imdct(lines),basis@lines/n,atol=1e-12)

    def test_windows(self):
        for n in (128,1024):
            for shape in (0,1):
                window = slope(n,shape)
                np.testing.assert_allclose(window**2+window[::-1]**2,1,atol=1e-12)

    def test_overlap(self):
        rng = np.random.default_rng(22)
        pcm = rng.normal(size=4096)
        n = 1024
        basis = np.cos(np.pi/n*(np.arange(2*n)[:,None]+.5+n/2)*(np.arange(n)+.5))
        decoder = Synthesis()
        for i in range(3):
            left = slope(n,i%2)
            right = slope(n,1-i%2)[::-1]
            frame = pcm[i*n:i*n+2*n]*np.concatenate([left,right])
            reconstructed = decoder.push(2*(frame@basis),0,i%2,1-i%2)
            if i:
                np.testing.assert_allclose(reconstructed,pcm[i*n:i*n+n],atol=1e-10)

    def test_streams(self):
        inputs = sorted((SUITE/'inp').glob('*.m*'))
        self.assertEqual(len(inputs),8)
        for path in inputs:
            with self.subTest(source=path.name), tempfile.TemporaryDirectory() as tmp:
                target = Path(tmp)/'result'
                report = json.loads(subprocess.check_output(
                    [HERE/'mpegh3ddc',path,'--synthesize','-o',target]))
                metrics = report['synthesis']
                self.assertEqual(metrics['frames'],469)
                self.assertGreater(metrics['snr_db'],120)
                self.assertLess(metrics['peak_error'],2e-6)
                self.assertEqual(report['core_samples'],480256)
                self.assertTrue(audio(target/'core-mix.wav').any())
                self.assertFalse((target/'spectra.bin').exists())
