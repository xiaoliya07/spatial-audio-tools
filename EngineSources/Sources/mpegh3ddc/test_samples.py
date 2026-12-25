import unittest
from io import BytesIO
from struct import pack

from samples import samples, write_stream, header
from transport import Bits


class Tables(unittest.TestCase):
    def test_runs(self):
        high = 2**32+16
        data = pack(">III",0,4,5) + pack(">IIQQQ",0,3,high,high+10,high+20)
        data += pack(">8I",0,2,1,2,1,3,1,1)
        tables = {b'stsz':(0,12),b'co64':(12,44),b'stsc':(44,76)}
        self.assertEqual(list(samples(data,tables,[(high,high+24)])),
                         [(high+i,4) for i in (0,4,10,14,20)])
        for bounds in [(high,high+23),(high+1,high+24)]:
            with self.assertRaises(ValueError):
                list(samples(data,tables,[bounds]))

    def test_packet_lengths(self):
        for length in [1,2046,2047,2048,65535]:
            bits = Bits(header(2,length))
            self.assertEqual(bits.read(5),9)
            self.assertEqual(bits.escaped(11,24,24),length)
            self.assertEqual(bits.pos,8*len(bits.data))

    def test_mhm1(self):
        out = BytesIO()
        write_stream(b'abc--def',out,'mhm1',b'',[(0,3),(5,3)])
        self.assertEqual(out.getvalue(),b'abcdef')
