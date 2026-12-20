import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np

from objects import pcm24
from render import bed_geometry
from samples import header
from test_decoder import HERE, audio
from test_lfe import six_channels
from test_scene import pack
from transport import config, packet_spans


def explicit_layout(indices, group_local):
    explicit = '01 00101 '+''.join(f'{i:07b}' for i in indices)
    reference = '00 000110' if group_local else explicit
    override = '1 '+explicit if group_local else '0'
    return pack(f'00001101 00011 001 00 {reference} 00000 000 00101 {override} '
                '0101 0 000000 000000 000000 10 000000 000000 0')


class ExplicitLayouts(unittest.TestCase):
    def test_native_routing(self):
        indices = [5,2,4,3,0,1]
        raw = six_channels()
        _,_,a,b = next(p for p in packet_spans(raw) if p[0]==1)
        for local in (False,True):
            with self.subTest(local=local), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                source = root/'input.mhas'
                cfg = explicit_layout(indices,local)
                source.write_bytes(raw[:a-2]+header(1,len(cfg))+cfg+raw[b:])
                output = root/'decoded'
                report = json.loads(subprocess.check_output(
                    [HERE/'mpegh3ddc',source,'--native','--cicp','19','-o',output]))
                parsed = report['configs']['1']
                layout = parsed['signal_groups'][0].get('layout',parsed)
                self.assertEqual(layout['speaker_indices'],indices)
                self.assertEqual(report['lfe_frames'],8)
                pcm = np.frombuffer((output/'bed.pcm').read_bytes().split(b'\n',1)[1],'<f4').reshape(-1,6)
                rendered = audio(output/'core-mix.wav')
                self.assertEqual(np.flatnonzero(rendered.any(axis=(0,2))).tolist(),[3])
                self.assertEqual(rendered[:,3].tobytes(),pcm24(pcm[:,3]))

    def test_unrecognized_index_or_count(self):
        cfg = config(explicit_layout([0,1,2,3,4,127],False))
        with self.assertRaisesRegex(ValueError,'127'):
            bed_geometry(cfg,6)
        with self.assertRaisesRegex(ValueError,'count mismatch'):
            bed_geometry(dict(layout_type=1,speaker_indices=[1]),2)

    def test_flexible(self):
        from transport import Bits, layout_info
        # A custom pair below the horizon, an indexed pair, centre and LFE.
        bits = Bits(pack('10 00101 1 0 11 0010001 1 00101001 1 0 1 '
                         '1 0010001 1 1 0000010 0 00 00000000 1 101'))
        info = layout_info(bits)
        self.assertEqual(bits.read(3),5)
        self.assertEqual(bed_geometry(info,6),
                         [[-41,-17],[41,-17],[30,35],[-30,35],[0,0],None])
        for bad in ('10 00000 0 0 00 000110 0 0 1',
                    '10 00000 0 0 00 100101', '10 00000 1 0 11 1011011'):
            with self.assertRaises(ValueError):
                layout_info(Bits(pack(bad)))

    def test_flexible_reference_and_group(self):
        flex = '10 00101 0 0 00 000110 0 0 1 1 0000010 1 0000011 0 00 010110 0 0 1'
        for ref,override in ((flex,'0'),('00 000010','1 '+flex)):
            cfg = config(pack(f'00001101 00011 001 00 {ref} 00000 000 00101 {override} '
                              '0101 0 000000 000000 000000 10 000000 000000 0'))
            group, = cfg['signal_groups']
            self.assertEqual(bed_geometry(group.get('layout',cfg),6),
                             [[30,0],[-30,0],[0,0],None,[110,0],[-110,0]])
            self.assertEqual([e['type'] for e in cfg['elements']],['sce']*3+['lfe','sce','sce'])

    def test_reordered_bed(self):
        from render import render, layouts
        cfg = config(explicit_layout([5,2,4,3,0,1],True))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            impulse = np.eye(6,dtype='<f4')*.25
            (root/'bed.pcm').write_bytes(b'BED1,48000,6\n'+impulse.tobytes())
            (root/'timeline.csv').touch()
            (root/'objects.f32').touch()
            render(root,cfg,layouts[6])
            expected = impulse[:,[4,5,1,3,2,0]]
            self.assertEqual(audio(root/'core-mix.wav').tobytes(),pcm24(expected))


class OutputLayouts(unittest.TestCase):
    def test_channel_routes(self):
        from geometry import layouts
        from render import bed_matrix
        from objects import Panner
        widths = [0,1,2,3,4,5,6,8,0,3,4,7,8,24,8,12,10,12,14,12,14]
        self.assertEqual(set(layouts),{i for i,n in enumerate(widths) if n})
        for index,axes in layouts.items():
            with self.subTest(cicp=index):
                self.assertEqual(len(axes),widths[index])
                np.testing.assert_array_equal(bed_matrix(axes,axes),np.eye(len(axes)))
                pan = Panner(axes)
                for channel,axis in enumerate(axes):
                    if axis is not None:
                        np.testing.assert_allclose(pan.gains(*axis),np.eye(len(axes))[channel],atol=1e-7)

    def test_dual_lfe_and_heights(self):
        from geometry import layouts
        from render import bed_matrix
        subs = bed_matrix([None],layouts[15])[0]
        self.assertEqual(np.flatnonzero(subs).tolist(),[3,6])
        self.assertAlmostEqual(subs@subs,1)
        self.assertEqual(layouts[18][6:8],[[150,0],[-150,0]])
        self.assertEqual(layouts[17][-1],[0,90])
        self.assertEqual(layouts[20][-2:],[[60,0],[-60,0]])
