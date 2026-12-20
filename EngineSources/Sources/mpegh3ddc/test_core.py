import csv
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from core import single_oam, coordinates, Unsupported
from transport import Bits, probe
from test_decoder import SUITE, HERE
from test_scene import pack


class CoreTests(unittest.TestCase):
    def test_predictions(self):
        cfg = dict(uniform=True,priority=False)
        old = [10,3,3,32,0]
        self.assertEqual(single_oam(Bits(pack('0 0 1 000 1 11 0 0 1 01 0')),cfg,old),
                         [9,3,3,33,0])
        self.assertEqual(single_oam(Bits(pack('0 1 0')),cfg,old),old)
        with self.assertRaises(Unsupported):
            single_oam(Bits(pack('0 0 0')),cfg,None)
        self.assertEqual(coordinates([0,0,3,32,10,5,3],False),(0,0,1,1,0,15,15,0.5))

    def test_headers(self):
        for path in (SUITE/'inp').glob('*.mhas'):
            summary = probe(path)['core']
            self.assertEqual(summary['counts'],{'fd':469,'independent':19})
            self.assertEqual(summary['first']['global_gain'],100)

    def test_no_backend(self):
        for cicp in (6,16,19):
            with tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)
                src = SUITE/'inp'/f'sine_1khz_cicp{cicp}'
                direct,reference = folder/'metadata',folder/'audio'
                result = json.loads(subprocess.check_output([
                    sys.executable,'-S',HERE/'mpegh3ddc',src.with_suffix('.mp4'),
                    '--metadata-only','--backend',folder/'missing','-o',direct]))
                self.assertEqual(result['direct_oam_frames'],469)
                self.assertFalse((direct/'mix.wav').exists())
                subprocess.check_output([HERE/'mpegh3ddc',src.with_suffix('.mhas'),'--reference','-o',reference])
                with (direct/'direct-oam.csv').open() as a,(reference/'timeline.csv').open() as b:
                    actual,expected = csv.reader(a),csv.reader(b)
                    next(actual)
                    next(expected)
                    self.assertEqual(next(expected),['MPEGH-OAM','2','48000','1'])
                    rows = list(actual)
                    self.assertEqual(len(rows),469)
                    self.assertEqual([list(map(float,r)) for r in rows],
                                     [list(map(float,r)) for r in expected])
