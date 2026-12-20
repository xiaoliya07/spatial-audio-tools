import csv
import io
import unittest
import tempfile
from pathlib import Path
import numpy as np
from objects import extract
from test_decoder import audio

from core import ObjectDecoder, Unsupported
from samples import header
from test_scene import pack
from transport import Bits, mhas


# Independent azimuths, locked elevation and radius, shared but adjustable gain,
# then separate width/height/depth triples and locked priority.
INTRA = """
    1
    00 00010100 11101100
    1 000010
    1 0011
    01 0100000
    00 0001010 00001 0011 0000000 00000 0000
    1 101
"""
# Only object 2 changes. Azimuth -2, gain +1, depth +1.
DELTA = '0 0 0 1 000 1 10 1 01 0 0 1 01'
# Object 1 receives new absolute values, object 2 is held.
ABSOLUTE = '0 1 1 00001000 0011111 0001100 00010 0010 0'


def frame(payload):
    body = pack(payload)
    encoded = ''.join(f'{byte:08b}' for byte in body)
    # Only the extension and leading CPE marker are needed for inspection.
    data = pack(f'1 1 0 {len(body):08b} {encoded} 00')
    return header(2,len(data))+data


class MultiObjectTests(unittest.TestCase):
    def test_updates(self):
        decoder = ObjectDecoder(2,dict(uniform=False,priority=True))
        initial = decoder.update(Bits(pack(INTRA)).read)
        self.assertEqual(initial,((20,2,3,32,10,1,3,5),(-20,2,3,32,0,0,0,5)))
        changed = decoder.update(Bits(pack(DELTA)).read)
        self.assertEqual(changed[0],initial[0])
        self.assertEqual(changed[1],(-22,2,3,33,0,0,1,5))
        last = decoder.update(Bits(pack(ABSOLUTE)).read)
        self.assertEqual(last[0],(8,2,3,31,12,2,2,5))
        self.assertEqual(last[1],changed[1])
        self.assertEqual(initial[1][0],-20)
        with self.assertRaises(ValueError):
            decoder.update(Bits(pack(INTRA)[:-1]).read)
        self.assertEqual(decoder.values,last)

    def test_sparse_subframes(self):
        cfg = pack("""
            00001101 00011 001 00 00 000110 00000 001 00001
            0001 0 11 0101 0010 0 0
            1 0 000011 0 1 0 00000
            01 0000 00 0 0 0
        """)
        stream = b'\xc0\x01\xa5'+header(1,len(cfg))+cfg
        stream += frame('1 '+INTRA+' 0 1 '+DELTA+' 0')
        stream += frame('0 1 '+ABSOLUTE+' 0 0')
        out = io.StringIO()
        result = mhas(stream,csv.writer(out))
        self.assertEqual(result['core']['object_events'],6)
        rows = list(csv.reader(io.StringIO(out.getvalue())))
        self.assertEqual([tuple(map(int,row[:2])) for row in rows],
                         [(0,1),(0,2),(512,1),(512,2),(1280,1),(1280,2)])
        self.assertEqual([float(row[2]) for row in rows],[30,-30,30,-33,12,-33])
        self.assertEqual([float(row[3]) for row in rows],[6]*6)

    def test_half_frame(self):
        decoder = ObjectDecoder(2,dict(uniform=False,priority=True,step=512))
        with self.assertRaises(Unsupported):
            decoder.packet(Bits(pack('1 '+DELTA+' 0')))
        events = decoder.packet(Bits(pack('1 '+INTRA+' 1 '+DELTA)))
        self.assertEqual([offset for offset,_ in events],[0,512])
        self.assertEqual(events[0][1][1][0],-20)
        self.assertEqual(events[1][1][1][0],-22)


    def test_render_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            np.array([[.25,0]]*8,dtype='<f4').tofile(folder/'objects.f32')
            (folder/'timeline.csv').write_text(
                'BED,0\nMPEGH-OAM,1,48000,2\n0,1,30,0,1,1\n0,2,-30,0,1,1\n')
            direct = folder/'direct-oam.csv'
            text = ('sample,object,azimuth,elevation,radius,gain,uniform,width,height,depth\n'
                    '0,1,-30,0,1,1,1,0,0,0\n0,2,30,0,1,1,1,0,0,0\n')
            for offset,expected,channel in [(0,'direct',1),(1,'backend',0)]:
                direct.write_text(text.replace('0,1,-30',f'{offset},1,-30'))
                result = extract(folder,[[30,0],[-30,0]])
                self.assertEqual(result['render_metadata'],expected)
                rendered = audio(folder/'objects-rendered.wav')
                self.assertTrue(rendered[:,channel].any())
                self.assertFalse(rendered[:,1-channel].any())
