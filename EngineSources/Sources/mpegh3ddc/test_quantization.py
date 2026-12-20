import json
import subprocess
import tempfile
import unittest
from pathlib import Path
import numpy as np

from quantization import RECORD, reconstruct
from test_decoder import HERE, SUITE, audio


class QuantizationTests(unittest.TestCase):
    def test_signed_lines(self):
        row = np.zeros((),dtype=RECORD)
        row['info'] = [0,1,1,3,2,0]
        row['groups'][0] = 1
        row['ends'][:2] = [4,8]
        row['scales'][:2] = [100,104]
        row['codes'][:9] = [-8,0,1,27,1,-1,8,0,77]
        actual = reconstruct(row,0,False)
        np.testing.assert_array_equal(actual[:8],[-16,0,1,81,2,-2,32,0])
        self.assertFalse(actual[8:].any())

    def test_group_boundaries(self):
        row = np.zeros((),dtype=RECORD)
        row['info'] = [1,8,3,14,1,0]
        row['groups'][:3] = [3,1,4]
        row['ends'][0] = 4
        row['scales'][[0,42,56]] = [100,104,96]
        row['codes'][:] = 1
        actual = reconstruct(row,1,True).reshape(8,128)
        np.testing.assert_array_equal(actual[:,0],[1,1,1,2,.5,.5,.5,.5])
        self.assertFalse(actual[:,4:].any())
        for field,index,value in [('groups',0,0),('ends',0,129),('info',5,1),('scales',0,256)]:
            bad = row.copy()
            bad[field][index] = value
            with self.assertRaises(ValueError):
                reconstruct(bad,1,True)

    def test_real_files(self):
        for path in sorted((SUITE/'inp').glob('*.m*')):
            with self.subTest(path=path.name), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp)/'audio'
                report = json.loads(subprocess.check_output(
                    [HERE/'mpegh3ddc',path,'--dequantize','-o',out]))
                stats = report['synthesis']
                self.assertTrue(stats['inverse_quantization'])
                self.assertEqual(stats['scale_source'],'bitstream')
                self.assertGreater(stats['scale_values'],20000)
                self.assertEqual(stats['spectral_values'],469*1024)
                self.assertLess(stats['spectral_peak_relative_error'],1e-6)
                self.assertGreater(stats['snr_db'],120)
                self.assertLess(stats['peak_error'],2e-6)
                self.assertTrue(audio(out/'core-mix.wav').any())
                self.assertFalse((out/'quantized.bin').exists())
