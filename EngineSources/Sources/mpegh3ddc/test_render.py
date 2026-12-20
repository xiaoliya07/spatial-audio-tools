import json
import subprocess
import tempfile
import unittest
from pathlib import Path
import numpy as np
from test_decoder import HERE, SUITE, audio
from render import layouts, render, bed_matrix
from objects import pcm24


class Rendering(unittest.TestCase):
    def test_joint(self):
        cfg = dict(reference_cicp=1,declared_objects=1,signal_groups=[
            dict(kind="channels",count=1),dict(kind="objects",count=1)])
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            signal = np.array([.5,-.25,.125,0],dtype='<f4')
            (folder/'bed.pcm').write_bytes(b'BED1,48000,1\n'+signal.tobytes())
            (-signal).tofile(folder/'objects.f32')
            (folder/'timeline.csv').write_text('BED,1\nMPEGH-OAM,1,48000,1\n0,1,0,0,1,1\n')
            report = render(folder,cfg,layouts[6])
            self.assertEqual(report['core_samples'],4)
            self.assertFalse(audio(folder/'core-mix.wav').any())
            signal.tofile(folder/'objects.f32')
            report = render(folder,cfg,layouts[6])
            self.assertEqual(report['core_clipped_values'],1)
            mix = audio(folder/'core-mix.wav')
            self.assertEqual(mix[:,2].tobytes(),pcm24(2*signal))
            self.assertFalse(mix[:,[0,1,3,4,5]].any())
            signal[:3].tofile(folder/'objects.f32')
            with self.assertRaisesRegex(ValueError,'lengths differ'):
                render(folder,cfg,layouts[6])

    def test_remap(self):
        for key in (6,12,13,16,19):
            np.testing.assert_allclose(bed_matrix(layouts[key],layouts[key]),
                                       np.eye(len(layouts[key])),atol=1e-8)
        stereo = bed_matrix(layouts[6],layouts[2])
        np.testing.assert_allclose(stereo[2],[2**-.5]*2)
        self.assertFalse(stereo[3].any())

    def test_real(self):
        for name in ('sine_1khz_000_cicp1.mhas','sine_1khz_cicp6.mp4'):
            with tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)/'result'
                report = json.loads(subprocess.check_output([
                    HERE/'mpegh3ddc',SUITE/'inp'/name,'--render-core','-o',folder]))
                mix = audio(folder/'core-mix.wav')
                self.assertEqual(mix.shape,(469*1024,6,3))
                self.assertEqual(report['core_hz'],48000)
                self.assertTrue(mix.any())
                self.assertFalse(mix[:,3].any())
                if report['objects']:
                    self.assertEqual(report['render_metadata'],'direct')
                    np.testing.assert_array_equal(mix,audio(folder/'objects-rendered.wav'))
                else:
                    self.assertFalse(mix[:,[0,1,3,4,5]].any())
                    raw = (folder/'bed.pcm').read_bytes().split(b'\n',1)[1]
                    self.assertEqual(mix[:,2].tobytes(),pcm24(np.frombuffer(raw,'<f4')))

    def test_replay_selection(self):
        import sys
        cfg = dict(reference_cicp=1,declared_objects=2,signal_groups=[
            dict(kind='channels',count=1),dict(kind='objects',count=2)])
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            signal = np.array([.125,-.0625,0],dtype='<f4')
            (folder/'bed.pcm').write_bytes(b'BED1,48000,1\n'+signal.tobytes())
            np.column_stack((2*signal,3*signal)).tofile(folder/'objects.f32')
            (folder/'timeline.csv').write_text('BED,1\nMPEGH-OAM,1,48000,2\n0,1,0,0,1,1\n0,2,0,0,1,1\n')
            (folder/'report.json').write_text(json.dumps(dict(backend='mpegh3ddc',configs={1:cfg})))
            original = {p:p.read_bytes() for p in folder.iterdir()}
            cmd = [sys.executable,HERE/'rerender.py',folder,'--cicp','6']
            for i,(flags,factor) in enumerate([
                    (['--solo-object','2'],3),
                    (['--mute-object','1'],4),
                    (['--solo-object','1','--solo-object','2'],5),
                    (['--object-trim','1','-6.020599913'],5)]):
                out = folder/f'{i}.wav'
                subprocess.check_output(cmd+flags+['-o',out])
                self.assertEqual(audio(out)[:,2].tobytes(),pcm24(factor*signal))
            self.assertEqual(original,{p:p.read_bytes() for p in original})
            bad = folder/'bad.wav'
            for flags in (['--mute-object','3'],['--solo-object','1','--solo-object','1'],
                          ['--object-trim','1','nan']):
                self.assertEqual(subprocess.run(cmd+flags+['-o',bad],capture_output=True).returncode,2)
                self.assertFalse(bad.exists())

    def test_stereo_rear_fold(self):
        from objects import Panner
        for rotation in (0, 20, -55):
            axes = [[rotation-30,0],None,[rotation+30,0]]
            pan = Panner(axes)
            for offset in range(-90,91):
                rear = pan.gains(rotation+180-offset,35)
                np.testing.assert_allclose(rear,pan.gains(rotation+offset,0),atol=1e-12)
                self.assertAlmostEqual(rear@rear,1)
                self.assertEqual(rear[1],0)
            a = pan.gains(rotation+179.99,0)
            b = pan.gains(rotation-179.99,0)
            self.assertLess(np.linalg.norm(a-b),.001)
            self.assertGreater(a[2],a[0])
            self.assertGreater(b[0],b[2])
        stereo = bed_matrix(layouts[11],layouts[2])
        np.testing.assert_allclose(stereo[-1],[2**-.5]*2)
        np.testing.assert_array_equal(stereo[4:6],np.eye(2))
