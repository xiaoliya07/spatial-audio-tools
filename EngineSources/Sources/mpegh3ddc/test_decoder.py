import json
import subprocess
import tempfile
import unittest
import wave
from pathlib import Path

import numpy as np
from transport import probe, mhas, mp4
from objects import extract, Panner, pcm24

HERE = Path(__file__).resolve().parent
SUITE = HERE.parents[1]/'Vendor/libmpegh/smoke_test_suite'


def audio(path):
    with wave.open(str(path)) as w:
        raw = w.readframes(w.getnframes())
        return np.frombuffer(raw,'u1').reshape(-1,w.getnchannels(),w.getsampwidth())


class TestDecoder(unittest.TestCase):
    def test_vectors(self):
        for path in sorted((SUITE/'inp').glob('*.m*')):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as temp:
                cicp = int(path.stem.split('cicp')[1])
                out = Path(temp)/'out'
                report = json.loads(subprocess.check_output(
                    [HERE/'mpegh3ddc','--reference',path,'--cicp',str(cicp),'-o',out]))
                entry = (report['configs']['1'] if path.suffix=='.mhas'
                         else report['entries'][0])
                self.assertEqual(entry['reference_cicp'],cicp)
                if path.suffix == '.mp4':
                    self.assertTrue(report['native_demux'])
                    self.assertEqual(report['access_units'],report['stream']['frames'])
                self.assertEqual(entry['declared_objects'], int(cicp != 1))
                self.assertEqual(entry['declared_objects'], report['objects'])
                self.assertEqual(entry['transport_signals'], 1)
                actual = audio(out/'mix.wav')[:,:,1:].copy().view('<i2').astype('i4')
                ref = audio(SUITE/'ref'/(path.stem+'.wav')).view('<i2')
                self.assertEqual(actual.shape,ref.shape)
                self.assertLessEqual(abs(actual-ref).max(),3)
                if cicp==6:
                    self.assertEqual(report['objects'],1)
                    self.assertTrue(audio(out/'object-001.wav').any())

    def test_mp4_demux(self):
        from transport import demux
        for path in (SUITE/'inp').glob('*.mp4'):
            native = SUITE/'inp'/(path.stem+'.mhas')
            with self.subTest(path=path), tempfile.TemporaryDirectory() as temp:
                target = Path(temp)/'output.mhas'
                report = demux(path,target)
                self.assertEqual(report['frames'],469)
                self.assertEqual(target.read_bytes(),native.read_bytes())

    def test_layouts(self):
        path = SUITE/'inp/sine_1khz_cicp6.mhas'
        original = None
        with tempfile.TemporaryDirectory() as temp:
            for cicp,channels in [(6,6),(12,8),(19,12),(2,2),(13,24)]:
                out = Path(temp)/str(cicp)
                subprocess.check_output([HERE/'mpegh3ddc','--reference',path,'--cicp',str(cicp),'-o',out])
                mix = audio(out/'mix.wav')
                self.assertEqual(mix.shape[1],channels)
                self.assertTrue(mix.any())
                objects = (out/'objects.f32').read_bytes()
                self.assertTrue(objects)
                if original is None:
                    original = objects
                self.assertTrue(original == objects)

    def test_errors(self):
        with self.assertRaises(ValueError):
            mhas(next((SUITE/'inp').glob('*.mhas')).read_bytes()[:-1])
        with self.assertRaises(ValueError):
            mp4(b'\0\0\0\x20moov')

    def test_objects(self):
        speakers = [[45,0],[-45,0],None,[0,90]]
        gains = Panner(speakers).gains(0,35)
        self.assertAlmostEqual(gains@gains,1)
        self.assertEqual(gains[2],0)
        self.assertAlmostEqual(gains[0],gains[1])
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            pcm = np.array([[.25,-.5]]*8,dtype='<f4')
            pcm.tofile(folder/'objects.f32')
            (folder/'timeline.csv').write_text(
                'BED,0\nMPEGH-OAM,1,48000,2\n0,1,45,0,1,1\n0,2,-45,0,1,1\n'
                '4,1,-45,0,1,1\n4,2,45,0,1,1\n')
            extract(folder,speakers)
            for i in (0,1):
                self.assertEqual(audio(folder/f'object-{i+1:03}.wav').tobytes(),pcm24(pcm[:,i]))
            mix = audio(folder/'objects-rendered.wav')
            self.assertEqual(mix.shape,(8,4,3))
            self.assertEqual(mix[0,0].tobytes(),pcm24(pcm[0,:1]))
            self.assertEqual(mix[-1,0].tobytes(),pcm24(pcm[0,1:]))


if __name__=='__main__':
    unittest.main()
