import json
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path

import numpy as np
from binaural import Ears, brir_filters
from objects import pcm24
from test_decoder import HERE, SUITE, audio


class Headphones(unittest.TestCase):
    def test_variable_blocks(self):
        rng = np.random.default_rng(19)
        signal = rng.normal(size=(601,4))
        for taps in (1,23,1025):
            bank = rng.normal(size=(taps,4,2))
            ears = Ears(bank)
            parts = [ears.push(x) for x in np.split(signal,[1,39,47,499])]
            actual = np.concatenate(parts+[ears.tail])
            for ear in range(2):
                expected = sum(np.convolve(signal[:,c],bank[:,c,ear]) for c in range(4))
                np.testing.assert_allclose(actual[:,ear],expected,atol=1e-11)

    def test_room(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for i in (1,2):
                with wave.open(str(root/f'speaker-{i:03}.wav'),'wb') as w:
                    w.setparams((2,3,48000,0,'NONE',''))
                    data = np.zeros((i+1,2))
                    data[i,i-1] = .5 if i==1 else -.25
                    w.writeframes(pcm24(data))
            with self.assertRaises(ValueError):
                brir_filters(root,[None,None],44100)
            path = SUITE/'inp/sine_1khz_000_cicp1.mhas'
            out = root/'decoded'
            report = json.loads(subprocess.check_output([sys.executable,HERE/'mpegh3ddc',
                    path,'--native','--brir',root,'--cicp','2','-o',out]))
            self.assertEqual(report['channels'],2)
            self.assertEqual(report['output_samples'],report['core_samples']+2)
            x = np.frombuffer((out/'bed.pcm').read_bytes().split(b'\n',1)[1],'<f4')
            result = audio(out/'core-mix.wav')
            for i,scale in enumerate((.5,-.25)):
                expected = np.pad(x.astype(float)*scale/np.sqrt(2),(i+1,1-i))
                actual = result[:,i].copy()
                words = np.zeros((len(actual),4),dtype='u1')
                words[:,1:] = actual
                np.testing.assert_allclose(words.view('<i4').ravel()/2**31,expected,atol=1/8388608)
