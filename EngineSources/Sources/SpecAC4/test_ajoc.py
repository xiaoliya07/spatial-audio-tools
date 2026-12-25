import unittest

from ajoc import coefficient, mix_subband


class TestAJOC(unittest.TestCase):
    def test_dequantization_tables_and_dry_wet_mix(self):
        self.assertEqual(coefficient(25, wet=False, coarse=True), 0)
        self.assertAlmostEqual(coefficient(100, wet=False, coarse=False), 5.0048828125)
        self.assertAlmostEqual(coefficient(0, wet=True, coarse=False), -2.001953125)
        self.assertEqual(
            mix_subband([1 + 2j, -1j], [4 - 2j], [[1, 2], [0, 1]], [[0.5], [0]]),
            [3 - 1j, -1j],
        )
        with self.assertRaises(ValueError):
            mix_subband([1], [], [[1, 2]], [[]])
