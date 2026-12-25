import struct
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as XML

from adm_master import CHNA_ROW, read_chunk, write_adm_master, write_chunk
from wave_adm import direct_speakers_metadata, pack_s24, read_wave, write_bed_adm


class TestWaveAdm(unittest.TestCase):
    def test_bw64_tracks_match_xml_and_pcm(self):
        samples = struct.pack('<4f', 0.5, -0.5, 0, -1)
        fmt = struct.pack('<4sIHHIIHH', b'fmt ', 16, 3, 2, 48000, 384000, 8, 32)
        body = b'WAVE' + fmt + struct.pack('<4sI', b'data', len(samples)) + samples
        with tempfile.TemporaryDirectory() as directory:
            source, output = (Path(directory) / name for name in ('source.wav', 'output.wav'))
            source.write_bytes(struct.pack('<4sI', b'RIFF', len(body)) + body)
            write_bed_adm(source, output, read_wave(source), 0)
            info = read_wave(output)
            self.assertEqual((info.channels, info.frames, info.encoding, info.bit_depth), (2, 2, 1, 24))
            wav = output.read_bytes()
            self.assertEqual(wav[:4], b'BW64')
            riff_size, data_size = struct.unpack_from('<QQ', wav, 20)
            self.assertEqual((riff_size, data_size), (len(wav) - 8, 12))
            xml_size = struct.unpack_from('<I', wav, 76)[0]
            xml = XML.fromstring(wav[80:80 + xml_size])
            chna_offset = 80 + xml_size + (xml_size & 1)
            self.assertEqual(struct.unpack_from('<4sIHH', wav, chna_offset), (b'chna', 84, 2, 2))
            self.assertEqual([node.attrib['UID'] for node in xml.findall('.//{*}audioTrackUID')],
                             ['ATU_00000001', 'ATU_00000002'])
            for index in (1, 2):
                binding = struct.unpack_from('<H12s14s11sx', wav, chna_offset + 12 + 40 * (index - 1))
                self.assertEqual(binding, (index, f'ATU_{index:08X}'.encode(),
                                           f'AT_0001{0x1000 + index:04X}_01'.encode(), b'AP_00011001'))
            self.assertEqual(wav[info.offset:info.offset + info.size],
                             bytes.fromhex('0000400000c0000000000080'))
            with self.assertRaises(FileExistsError):
                write_bed_adm(source, output, read_wave(source), 0)

    def test_s24_refuses_overload_and_nonfinite_audio(self):
        for sample in (1, -1.01, float('inf'), float('nan')):
            with self.subTest(sample=sample), self.assertRaisesRegex(ValueError, 'would clip'):
                pack_s24(struct.pack('<f', sample))

    def test_master_groups_lfe_into_bed_and_renumbers_objects(self):
        # Forge's staged object export puts LFE and dynamic objects in separate packs.
        axml, chna = direct_speakers_metadata([('LFE', 0, 0), ('Object 2', 0, 0), ('Object 3', 0, 0)], 48000)
        root = XML.fromstring(axml)
        adm = root.find('.//{*}audioFormatExtended')
        bed_pack = adm.find('{*}audioPackFormat')
        bed = adm.find('{*}audioObject')
        content = adm.find('{*}audioContent')
        bindings = bytearray(chna[:4])
        bindings.extend(chna[4:44])
        for slot in (2, 3):
            suffix = f'{0x1000 + slot:04X}'
            old = f'0001{suffix}'
            new = f'0003{suffix}'
            uid = f'ATU_{slot:08X}'
            bed.remove(bed.find(f'{{*}}audioTrackUIDRef[.="{uid}"]'))
            bed_pack.remove(bed_pack.find(f'{{*}}audioChannelFormatIDRef[.="AC_{old}"]'))
            pack_id = f'AP_{new}'
            pack = XML.SubElement(adm, 'audioPackFormat', audioPackFormatID=pack_id, typeDefinition='Objects')
            XML.SubElement(pack, 'audioChannelFormatIDRef').text = f'AC_{old}'
            obj_id = f'AO_{suffix}'
            XML.SubElement(content, 'audioObjectIDRef').text = obj_id
            obj = XML.SubElement(adm, 'audioObject', audioObjectID=obj_id, audioObjectName=f'Object {slot}')
            XML.SubElement(obj, 'audioPackFormatIDRef').text = pack_id
            XML.SubElement(obj, 'audioTrackUIDRef').text = uid
            channel = adm.find(f'{{*}}audioChannelFormat[@audioChannelFormatID="AC_{old}"]')
            channel.set('typeDefinition', 'Objects')
            channel.set('typeLabel', '0003')
            block = channel.find('{*}audioBlockFormat')
            block.remove(block.find('{*}speakerLabel'))
            block.set('rtime', '00:00:00.000000000')
            adm.find(f'{{*}}audioTrackUID[@UID="{uid}"]/{{*}}audioPackFormatIDRef').text = pack_id
            bindings.extend(CHNA_ROW.pack(slot, uid.encode(), f'AT_{old}_01'.encode(), pack_id.encode()))

        with tempfile.TemporaryDirectory() as directory:
            staged, master = (Path(directory) / name for name in ('staged.wav', 'master.wav'))
            samples = bytes.fromhex('010203040506070809' '110000220000330000')
            with staged.open('wb') as out:
                out.write(struct.pack('<4sI4s', b'RIFF', 0, b'WAVE'))
                write_chunk(out, b'fmt ', struct.pack('<HHIIHH', 1, 3, 48000, 432000, 9, 24))
                write_chunk(out, b'data', samples)
                write_chunk(out, b'axml', XML.tostring(root))
                write_chunk(out, b'chna', bindings)
                length = out.tell()
                out.seek(4)
                out.write(struct.pack('<I', length - 8))
            write_adm_master(staged, master)
            info = read_wave(master)
            self.assertEqual((info.channels, info.frames), (8, 2))
            with master.open('rb') as source:
                pcm = read_chunk(source, info.chunks[b'data'])
                graph = XML.fromstring(read_chunk(source, info.chunks[b'axml']))
                rows = list(CHNA_ROW.iter_unpack(read_chunk(source, info.chunks[b'chna'])[4:]))
            self.assertEqual(pcm, bytes.fromhex('000000000000000000010203000000000000040506070809'
                                                '000000000000000000110000000000000000220000330000'))
            objects = graph.findall('.//{*}audioObject')
            self.assertEqual([obj.get('audioObjectName') for obj in objects], ['Bed', 'Object 1', 'Object 2'])
            self.assertEqual([row[0] for row in rows], list(range(1, 9)))
            bed_id = objects[0].findtext('{*}audioPackFormatIDRef')
            self.assertEqual([row[3].decode() for row in rows[:6]], [bed_id] * 6)
            self.assertEqual([ref.text for ref in objects[0].findall('{*}audioTrackUIDRef')],
                             [row[1].decode() for row in rows[:6]])
            fourth = graph.find('.//{*}audioChannelFormat[@audioChannelFormatID="AC_00011004"]')
            self.assertEqual(fourth.findtext('{*}audioBlockFormat/{*}speakerLabel'), 'RC_LFE')
