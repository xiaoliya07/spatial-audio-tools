import unittest
from pathlib import Path
from scene import scene
from transport import Bits, mhas


def pack(fields):
    bits = ''.join(fields.split())
    return int(bits, 2).to_bytes((len(bits)+7)//8, 'big') if len(bits)%8 == 0 else pack(bits+'0'*(-len(bits)%8))


class SceneTests(unittest.TestCase):
    def test_scene_packet(self):
        # Two groups, one language switch and a two-condition preset.
        fields = """
        1 1 00001010 0000010
        0000011 1 1 0 1 111100 00101 0000001 1 0000000
        0000100 0 0 1 0000001 0000010 00011 00100 0101 0110 0 0000000 0 0000010
        00001 00100 1 1 00001 0000011 0000100 0000011
        00001 00010 00011 0001
        0000011 1 0 1 10000000 1 0
        0000100 0
        0011
        0010 0000000000000110 0000000 0000011 0010 1 01100101 01101110 01100111 00000
        1111 0000000000000001 11111111
        0101 0000000000000111 0000000 00010 0000 01100101 01101110 01100111 00000000 01000001
        0000010
        """
        payload = pack(fields)
        source = Path(__file__).resolve().parents[2]/'Vendor/libmpegh/smoke_test_suite/inp'
        data = next(source.glob('*p6.mhas')).read_bytes()
        packet = (0x6800 + len(payload)).to_bytes(2,'big') + payload
        info, = mhas(data[:17]+packet+data[17:])['mae']
        self.assertEqual(info['scene_id'],10)
        self.assertEqual(info['groups'][0]['element_ids'],[0,1])
        self.assertEqual(info['groups'][0]['gain_codes'],[60,5])
        self.assertEqual(info['groups'][1]['position_codes']['distance'],[5,6])
        self.assertEqual(info['switch_groups'][0]['default_group'],3)
        self.assertEqual(info['presets'][0]['conditions'][0]['gain_code'],128)
        self.assertFalse(info['presets'][0]['conditions'][1]['on'])
        self.assertEqual(info['datasets'][0]['records'][0]['language'],'eng')
        self.assertEqual(info['datasets'][2]['records'][0]['names'][0]['text'],'A')
        self.assertEqual(info['max_id'],2)
        for end in range(len(payload)):
            with self.assertRaises(ValueError):
                scene(Bits(payload[:end]))

    def test_auxiliary(self):
        self.assertEqual(scene(Bits(pack('0 0000010 0000101'))),
                         dict(main=False,id_offset=3,max_id=5))
