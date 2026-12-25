import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from objects import Panner, extract
from render import layouts
from test_decoder import HERE, SUITE, audio


class SpreadTests(unittest.TestCase):
    def test_geometry(self):
        pan = Panner(layouts[19])
        for az,el in [(0,0),(179,0),(45,89),(-175,30)]:
            np.testing.assert_array_equal(pan.spread(az,el,0,0),pan.gains(az,el))
            g = pan.spread(az,el,60,30)
            self.assertAlmostEqual(g@g,1)
            self.assertEqual(g[3],0)
        horizontal = pan.spread(0,0,40,0)
        self.assertGreater(horizontal[0],0)
        self.assertAlmostEqual(horizontal[0],horizontal[1])
        self.assertAlmostEqual(horizontal[8],0,places=6)
        self.assertGreater(pan.spread(0,0,0,40)[8],0)

    def test_dynamic_spread(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            np.full(16,.25,dtype='<f4').tofile(folder/'objects.f32')
            path = folder/'timeline.csv'
            start = 'BED,0\nMPEGH-OAM,2,48000,1\n0,1,0,0,1,1,1,0,0,0\n'
            path.write_text(start+'8,1,0,0,1,1,0,45,0,0.5\n')
            self.assertEqual(extract(folder,layouts[6])['spread_events'],1)
            data = audio(folder/'objects-rendered.wav')
            self.assertFalse(data[0,0].any())
            self.assertTrue(data[8,0].any())
            self.assertFalse(data[:,3].any())
            path.write_text(start+'8,1,0,0,1,1,0,45,nan,0\n')
            with self.assertRaisesRegex(ValueError,'spread'):
                extract(folder,layouts[6])

    def test_real_trim(self):
        with tempfile.TemporaryDirectory() as tmp:
            folders = [Path(tmp)/x for x in ('base','edited')]
            for i,folder in enumerate(folders):
                cmd = [HERE/'mpegh3ddc',SUITE/'inp/sine_1khz_cicp6.mhas',
                       '--render-core','-o',folder]
                if i:
                    cmd.extend(['--object-trim','1','-6.020599913'])
                report = json.loads(subprocess.check_output(cmd))
                self.assertEqual(report['oam_version'],2)
                self.assertEqual(report['spread_events'],0)
            for name in ('objects.f32','timeline.csv','object-001.wav','mix.wav'):
                self.assertTrue((folders[0]/name).read_bytes()==(folders[1]/name).read_bytes())
            def signed(path):
                b = audio(path/'core-mix.wav').astype('i4')
                return ((b[...,2]<<24)|(b[...,1]<<16)|(b[...,0]<<8))>>8
            base,edited = map(signed,folders)
            self.assertTrue(base.any())
            self.assertLessEqual(np.max(np.abs(base-2*edited)),1)
