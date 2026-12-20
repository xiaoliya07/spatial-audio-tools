import io
import json
import subprocess
import sys
import tempfile
import unittest
from importlib.util import find_spec
from pathlib import Path

import numpy as np
from loudness import Programme, integrated, weight
from test_decoder import HERE, SUITE, audio


class Gating(unittest.TestCase):
    def test_gate(self):
        self.assertIsNone(integrated(np.array([0.,1e-9])))
        self.assertAlmostEqual(integrated(np.array([0.,1e-4,.1,.1])),-10.691)

    def test_directions(self):
        self.assertEqual(weight(None),0)
        for az,el,expected in [(60,0,1.41),(-120,29,1.41),(110,30,1),(135,0,1)]:
            self.assertEqual(weight([az,el]),expected)


@unittest.skipUnless(find_spec('scipy'),'optional scipy required')
class Meter(unittest.TestCase):
    def test_tone(self):
        for hz in (44100,48000):
            x = np.sin(2*np.pi*997*np.arange(hz)/hz)*.1
            signal = np.column_stack([x,5*x])
            meter = Programme(io.BytesIO(),hz,[[0,0],None],-30)
            for block in np.split(signal,[1,500,2100,23745]):
                meter.push(block)
            out = []
            info = meter.finish(out.append)
            self.assertEqual(info['blocks'],7)
            self.assertAlmostEqual(info['input_lufs'],-23.01,delta=.05)
            self.assertAlmostEqual(info['output_lufs'],-30)
            np.testing.assert_allclose(np.concatenate(out),signal*10**(info['gain_db']/20))

    def test_silent_and_short(self):
        for n,value in [(20000,0),(1200,.1)]:
            meter = Programme(io.BytesIO(),48000,[[0,0]],-23)
            signal = np.full((n,1),value,dtype=float)
            meter.push(signal)
            out = []
            info = meter.finish(out.append)
            self.assertIsNone(info['input_lufs'])
            np.testing.assert_array_equal(np.concatenate(out),signal)

    def test_ceiling(self):
        meter = Programme(io.BytesIO(),48000,[[0,0]],-10)
        x = np.zeros((48000,1))
        x[300] = 1
        meter.push(x)
        out = []
        info = meter.finish(out.append)
        self.assertTrue(info['sample_peak_limited'])
        self.assertAlmostEqual(np.concatenate(out).max(),10**(-1/20))
        self.assertLess(info['output_lufs'],-10)

    def test_native(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)/'out'
            result = json.loads(subprocess.check_output([sys.executable,HERE/'mpegh3ddc',
                SUITE/'inp/sine_1khz_000_cicp1.mhas','--native','--target-lufs','-24',
                '--cicp','2','-o',folder]))
            self.assertAlmostEqual(result['loudness']['output_lufs'],-24)
            self.assertEqual(result['output_samples'],480256)
            pcm = audio(folder/'core-mix.wav')
            self.assertTrue(pcm.any())
            np.testing.assert_array_equal(pcm[:,0],pcm[:,1])
