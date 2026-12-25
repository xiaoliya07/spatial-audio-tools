import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import numpy as np
from calibration import Calibration
from objects import Panner
from render import layouts
from test_decoder import HERE, SUITE, audio


class RoomTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)/'room.json'

    def room(self, **data):
        self.path.write_text(json.dumps(data))
        return Calibration(self.path,2,48000)

    def test_integer_delay(self):
        room = self.room(distance_m=[1.715,3.43],latency_ms=[1,0],trim_db=[-6,0])
        block = np.zeros((7,2))
        block[6] = 1
        out = np.vstack([room.push(block[:5]),room.push(block[5:]),room.tail])
        self.assertEqual(out.shape,(199,2))
        self.assertEqual(np.count_nonzero(out),2)
        self.assertEqual(out[6,1],1)
        self.assertAlmostEqual(out[198,0],.5*10**(-6/20))

    def test_fractional_phase(self):
        for frequency in [100,1000,12000,18000]:
            room = self.room(distance_m=[2,2],latency_ms=[0,12.5/48])
            phase = 2*np.pi*frequency/48000
            x = np.zeros((100,2))
            x[7] = 1
            blocks = [room.push(b) for b in np.split(x,[1,5,8,10,55])]
            response = np.vstack(blocks+[room.tail])
            gain = np.exp(-1j*phase*np.arange(len(response))) @ response
            self.assertLess(abs(gain[0]/gain[1]-np.exp(-1j*12.5*phase)),.0003)
            np.testing.assert_allclose(response.sum(axis=0),1,atol=1e-12)

    def test_invalid(self):
        for data in [{},dict(distance_m=[1]),dict(distance_m=[0,1]),
                     dict(distance_m=[1,1],trim_db=[0,float('nan')]),
                     dict(distance_m=[1,2],latency_ms=[-1,0])]:
            with self.assertRaises(ValueError):
                self.room(**data)

    def test_planar_projection(self):
        pan = Panner(layouts[2])
        np.testing.assert_allclose(pan.gains(0,45),[2**-.5]*2)
        np.testing.assert_allclose(pan.gains(15,-40),pan.gains(15,0))
        np.testing.assert_allclose(Panner(layouts[6]).gains(90,90),
                                   np.array([1,1,1,0,1,1])/np.sqrt(5))

    def test_native(self):
        self.room(distance_m=[1,1],latency_ms=[0,1])
        folder = self.path.parent/'out'
        report = json.loads(subprocess.check_output([HERE/'mpegh3ddc',
            SUITE/'inp/sine_1khz_000_cicp1.mhas','--native','--cicp','2',
            '--calibration',self.path,'-o',folder]))
        self.assertEqual(report['output_samples'],report['core_samples']+48)
        raw = audio(folder/'core-mix.wav')
        self.assertFalse(raw[:48,0].any())
        self.assertFalse(raw[-48:,1].any())
        self.assertTrue(raw[:,0].any())
        np.testing.assert_array_equal(raw[48:,0],raw[:-48,1])
