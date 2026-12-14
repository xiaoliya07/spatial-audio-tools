import io
import math
import struct
import tempfile
import unittest
from pathlib import Path

from checkpoint import synthesize
from decode import shared_objects
from specac4 import crc16, parse_raw_header, playback_index, sync_frames
from synthesis import Synthesis, imdct, kbd, reconstruct_band


class TestPresentationObjects(unittest.TestCase):
    def test_shared_object_matches_coded_source_across_local_numbers(self):
        def presentation(index, layer, name, substream, signal):
            return dict(presentation=index, layer=layer,
                        objects=[dict(name=name, substream=substream, signal=signal)])

        outputs = [presentation(0, 'full', 'Object 1', 3, 2),
                   presentation(1, 'full', 'Object 4', 3, 2),
                   presentation(2, 'full', 'Object 1', 8, 2),
                   presentation(3, 'core', 'Object 1', 3, 2)]
        self.assertEqual(shared_objects(outputs), [dict(layer='full', substream=3, signal=2, references=[
            dict(presentation=0, name='Object 1', group=None), dict(presentation=1, name='Object 4', group=None)])])


class TestFrames(unittest.TestCase):
    raw = bytes.fromhex('800770')

    def test_playback_index_follows_source_in_shared_directory(self):
        frame = bytes.fromhex('ac400003') + self.raw
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            first, second = cache / 'first.ac4', cache / 'second.ac4'
            first.write_bytes(frame)
            second.write_bytes(frame * 2)
            for source in (first, second, first):
                _, index = playback_index(source, cache)
                self.assertEqual(index['offsets'][-1], source.stat().st_size)
            first.write_bytes(frame * 3)
            _, index = playback_index(first, cache)
            self.assertEqual(index['offsets'][-1], len(frame) * 3)

    def test_annex_g_size_fields_and_crc(self):
        self.assertEqual(crc16(b'123456789'), 0xfee8)
        short = bytes.fromhex('ac400003') + self.raw
        protected = bytes.fromhex('ffff000003') + self.raw
        long = bytes.fromhex('ac41') + protected + crc16(protected).to_bytes(2, 'big')
        ((first, crc1), (second, crc2)) = sync_frames(io.BytesIO(short + long))
        self.assertEqual(first, second)
        self.assertEqual((first.version, first.codec_samples, first.presentations), (2, 2048, 1))
        self.assertTrue(first.global_iframe)
        self.assertFalse(crc1)
        self.assertTrue(crc2)
        with self.assertRaisesRegex(ValueError, 'CRC mismatch'):
            list(sync_frames(io.BytesIO(long[:-1] + bytes([long[-1] ^ 1]))))
        with self.assertRaisesRegex(ValueError, 'truncated sync frame'):
            list(sync_frames(io.BytesIO(long[:-1])))
        with self.assertRaisesRegex(ValueError, 'truncated TOC'):
            parse_raw_header(self.raw[:2])


class TestSynthesis(unittest.TestCase):
    def test_dequantization_recovers_sign_and_gain(self):
        for actual, expected in zip(reconstruct_band([-8, 0, 8], 104), [-32, 0, 32]):
            self.assertAlmostEqual(actual, expected)
        with self.assertRaises(ValueError):
            reconstruct_band([8192], 100)

    def test_imdct_matches_cosine_definition(self):
        n = 96
        for k in (0, 1, 23, 95):
            spectrum = [0.0] * n
            spectrum[k] = 1.0
            expected = [math.cos(math.pi / n * (i + 0.5 + n / 2) * (k + 0.5)) / n
                        for i in range(2 * n)]
            self.assertLess(max(abs(a - b) for a, b in zip(imdct(spectrum), expected)), 2e-15)

    def test_switching_emits_each_sample_and_keeps_overlap(self):
        left = kbd(1536, 96)
        self.assertLess(max(abs(a*a + b*b - 1) for a, b in zip(left, reversed(left))), 2e-15)
        state = Synthesis(1536)
        short = [1.0] + [0.0] * 95
        self.assertEqual(len(state.push(short)), 96)
        self.assertEqual(len(state.push([0.0] * 192)), 192)
        # The centered partial block is delayed in the composition buffer.
        tail = [sample for _ in range(16) for sample in state.push([0.0] * 96)]
        self.assertTrue(any(tail))
        self.assertFalse(any(state.push([0.0] * 96)))
        self.assertEqual(len(state.overlap), 1536)

    def test_wav_preserves_overs_and_accounts_for_frames(self):
        document = dict(sample_rate=48000, full_length=1536, blocks=[
            [dict(indices=[8191] + [0] * 1535, scale_factor=255)]
        ])
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'out.wav'
            info = synthesize(document, output)
            wav = output.read_bytes()
            self.assertEqual(struct.unpack_from('<I', wav, 4)[0], len(wav) - 8)
            self.assertEqual(struct.unpack_from('<H', wav, 20)[0], 3)
            self.assertEqual((info['frames'], wav[48:52]), (1536, b'data'))
            self.assertGreater(info['peak'], 1)
            with self.assertRaises(FileExistsError):
                synthesize(document, output)


if __name__ == '__main__':
    unittest.main()
