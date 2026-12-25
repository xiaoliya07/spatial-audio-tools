import unittest
import numpy as np
from scalefactors import ALPHABET, difference, groups, boundaries, read_scales
from quantization import RECORD, with_direct_scales
from transport import Bits
from test_scene import pack


class ScaleTests(unittest.TestCase):
    def test_prefixes(self):
        self.assertEqual(sorted(sum(ALPHABET,())),list(range(-60,61)))
        self.assertEqual(sum(len(row) << (19-size)
                             for size,row in enumerate(ALPHABET,1)),1<<19)
        for code,value in [('0',0),('100',-1),('1010',1),('11011',3),
                           ('1111111111111111111',-47)]:
            bits = Bits(pack(code))
            self.assertEqual(difference(bits),value)
            self.assertEqual(bits.pos,len(code))
        with self.assertRaises(ValueError):
            difference(Bits(b'\xff\xff'))

    def test_short_groups(self):
        self.assertEqual(groups(0),[1]*8)
        self.assertEqual(groups(127),[8])
        self.assertEqual(groups(54),[1,3,3,1])
        self.assertEqual((len(boundaries(False)),boundaries(False)[-1]),(49,1024))
        self.assertEqual((len(boundaries(True)),boundaries(True)[-1]),(14,128))
        fields = dict(sequence=2,grouping=54,max_sfb=2,independent=False,global_gain=99)
        bits = Bits(pack('0 0 100 0 1010 0 0 0 100'))
        sizes,_,_,values = read_scales(bits,fields)
        self.assertEqual(sizes,[1,3,3,1])
        self.assertEqual(values,[99,98,98,99,99,99,99,98])
        self.assertEqual(bits.pos,16)

    def test_overflow(self):
        fields = dict(sequence=0,max_sfb=2,independent=True,global_gain=255)
        with self.assertRaisesRegex(ValueError,'8-bit'):
            read_scales(Bits(pack('0 0 0 1010')),fields)

    def test_independent_descriptor(self):
        row = np.zeros((),dtype=RECORD)
        row['info'] = [0,1,1,49,1,0]
        row['groups'][0] = 1
        row['ends'][0] = 4
        row['scales'][0] = 99
        row['codes'][0] = -10
        side = ([1],boundaries(False),1,[99])
        direct = with_direct_scales(row,side,3)
        row['scales'][0] = 100
        self.assertEqual(direct['scales'][0],99)
        self.assertEqual(direct['codes'][0],-10)
        with self.assertRaisesRegex(ValueError,'frame 3'):
            with_direct_scales(row,side,3)
