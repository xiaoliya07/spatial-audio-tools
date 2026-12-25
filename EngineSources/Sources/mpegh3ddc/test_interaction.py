import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import numpy as np
from interaction import resolve
from samples import header
from test_decoder import HERE, SUITE, audio
from test_scene import pack
from transport import packet_spans, probe


class InteractionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.settings = self.root/'controls.json'

    def fixture(self,name):
        # Group 3 controls element zero, allows -4 to +5 dB. Preset 2
        # adds -3 dB. Preset 4 locks the gain at its default.
        meta = pack("""
            1 1 00001010 0000001
            0000011 1 1 0 1 111100 00101 0000000 1 0000000
            00000 00010
            00010 00000 0000 0000011 1 0 1 10111001 0 0
            00100 00000 0000 0000011 1 1 0 0 0
            0000 0000000
        """)
        raw = (SUITE/'inp'/name).read_bytes()
        end = next(b for k,_,_,b in packet_spans(raw) if k==1)
        stop = [b for k,_,_,b in packet_spans(raw) if k==2][10]
        path = self.root/'with-scene.mhas'
        path.write_bytes(raw[:end]+header(3,len(meta))+meta+raw[end:stop])
        return path

    def test_native_and_saved(self):
        for name in ('sine_1khz_cicp6.mhas','sine_1khz_000_cicp1.mhas'):
            with self.subTest(name=name):
                path = self.fixture(name)
                out = self.root/name
                self.settings.write_text('{"preset":2,"groups":{"3":{"gain_db":1}}}')
                info = json.loads(subprocess.check_output([HERE/'mpegh3ddc',path,'--native',
                    '--scene',self.settings,'--cicp','6','-o',out]))
                self.assertAlmostEqual(info['interaction']['linear_gains'][0],10**(-2/20))
                baseline = self.root/(name+'.wav')
                cmd = [sys.executable,HERE/'rerender.py',out,'--cicp','6']
                subprocess.check_output(cmd+['-o',baseline])
                def pcm(p):
                    padded = np.zeros((len(audio(p)),6,4),dtype='u1')
                    padded[:,:,1:] = audio(p)
                    return padded.view('<i4').astype(float)/2**31
                plain = pcm(baseline)
                self.assertGreater(abs(plain).max(),.01)
                np.testing.assert_allclose(pcm(out/'core-mix.wav'),plain*10**(-2/20),atol=1.3e-7)
                self.settings.write_text('{"groups":{"3":{"on":false}}}')
                muted = self.root/(name+'-muted.wav')
                subprocess.check_output(cmd+['--scene',self.settings,'-o',muted])
                self.assertFalse(audio(muted).any())
                if info['objects']:
                    self.assertTrue(audio(out/'object-001.wav').any())

    def test_permissions(self):
        stream = probe(self.fixture('sine_1khz_cicp6.mhas'))
        for preset,gain in ((2,-2),(2,9),(4,0),(8,1)):
            self.settings.write_text(json.dumps(dict(preset=preset,groups={'3':dict(gain_db=gain)})))
            with self.assertRaises(ValueError):
                resolve(stream,self.settings)
        self.settings.write_text('{}')
        stream['mae'][0]['before_frame'] = 1
        with self.assertRaises(ValueError):
            resolve(stream,self.settings)

    def test_switch(self):
        stream = probe(self.fixture('sine_1khz_cicp6.mhas'))
        scene = stream['mae'][0]
        stream['configs'][1]['transport_signals'] = 2
        scene['max_id'] = 1
        scene['groups'].append(dict(id=7,element_ids=[1],default_on=False,switchable=False))
        scene['switch_groups'] = [dict(id=1,default_group=3,group_ids=[3,7],switchable=False)]
        for choice,expected in (({},[1,0]),({'1':7},[0,1])):
            self.settings.write_text(json.dumps(dict(switches=choice)))
            self.assertEqual(resolve(stream,self.settings)['linear_gains'],expected)
        for bad in [None,9]:
            self.settings.write_text(json.dumps(dict(switches={'1':bad})))
            with self.assertRaises(ValueError):
                resolve(stream,self.settings)

    def test_embedded_scene(self):
        from transport import mhas
        raw = self.fixture('sine_1khz_000_cicp1.mhas').read_bytes()
        parts = list(packet_spans(raw))
        a,b = next((a,b) for k,_,a,b in parts if k==1)
        start,end = next((a,b) for k,_,a,b in parts if k==3)
        size = end-start
        original = ''.join(f'{v:08b}' for v in raw[a:b])
        scene_bits = ''.join(f'{v:08b}' for v in raw[start:end])
        # Single SCE fixture ends exactly at the config extension flag.
        prefix = original[:-1]+f'1 00 0011 1111 {size-15:08b}'
        cfg = pack(prefix+scene_bits)
        stream = mhas(header(1,len(cfg))+cfg+raw[end:])
        self.assertEqual(stream['mae'][0]['source'],'config')
        self.settings.write_text('{"preset":2}')
        self.assertEqual(resolve(stream,self.settings)['groups'][3]['gain_db'],-3)
        with self.assertRaises(ValueError):
            mhas(header(1,len(cfg)-1)+cfg[:-1]+raw[end:])

    def positioned(self):
        raw = self.fixture('sine_1khz_cicp6.mhas').read_bytes()
        # Object group 3 allows +/-90 degrees horizontally, +/-30 vertically.
        # Both presets move the rear object 90 degrees toward the right.
        meta = pack("""
            1 0 0000001
            0000011 1 1 1 0111100 0111100 01010 01010 1100 1100
            0 0000000 1 0000000
            00000 00010
            00010 00000 0000 0000011 1 0 0 0 1 10111100 100000 1100
            00100 00000 0000 0000011 1 0 0 1 1 10111100 100000 1100
            0000 0000000
        """)
        path = self.root/'moving.mhas'
        _,_,a,b = next(t for t in packet_spans(raw) if t[0]==3)
        path.write_bytes(raw[:a-2]+header(3,len(meta))+meta+raw[b:])
        return path

    def test_position_routing(self):
        source = self.positioned()
        out = self.root/'native'
        self.settings.write_text('{"preset":2}')
        report = json.loads(subprocess.check_output([HERE/'mpegh3ddc',source,'--native',
                '--scene',self.settings,'--cicp','19','-o',out]))
        self.assertEqual(report['interaction']['object_offsets'],[[90,0]])
        self.assertEqual((out/'direct-oam.csv').read_text().splitlines()[1].split(',')[2],'-180')
        right = audio(out/'core-mix.wav')
        self.assertEqual(np.flatnonzero(right.any(axis=(0,2))).tolist(),[7])
        self.settings.write_text('{"preset":2,"groups":{"3":{"azimuth":-90}}}')
        dest = self.root/'left.wav'
        subprocess.check_output([sys.executable,HERE/'rerender.py',out,'--cicp','19',
                                 '--scene',self.settings,'-o',dest])
        left = audio(dest)
        self.assertEqual(np.flatnonzero(left.any(axis=(0,2))).tolist(),[6])
        np.testing.assert_array_equal(left[:,6],right[:,7])
        np.testing.assert_array_equal(left[:,6],audio(out/'object-001.wav')[:,0])

    def test_position_limits(self):
        stream = probe(self.positioned())
        for pid,change in [(4,dict(azimuth=0)),(2,dict(azimuth=91.5)),
                           (2,dict(elevation=-33)),(2,dict(azimuth=1)),
                           (2,dict(elevation=True))]:
            self.settings.write_text(json.dumps(dict(preset=pid,groups={'3':change})))
            with self.assertRaises(ValueError):
                resolve(stream,self.settings)
        self.settings.write_text('{"preset":2,"groups":{"3":{"elevation":-30}}}')
        self.assertEqual(resolve(stream,self.settings)['object_offsets'],[[90,-30]])
        stream['mae'][0]['presets'][0]['conditions'][0]['position_codes'][2] = 9
        with self.assertRaisesRegex(ValueError,'distance'):
            resolve(stream,self.settings)

    def test_poles(self):
        from objects import shifted_direction
        self.assertEqual(shifted_direction(175,0,[15,0]),(-170,0))
        self.assertEqual(shifted_direction(30,84,[0,12]),(-150,84))
        self.assertEqual(shifted_direction(-30,-84,[0,-12]),(150,-84))

    def test_midstream_muting(self):
        for name in ('sine_1khz_cicp6.mhas','sine_1khz_000_cicp1.mhas'):
            path = self.fixture(name)
            data = path.read_bytes()
            packets = list(packet_spans(data))
            start,end = next((a,b) for k,_,a,b in packets if k==3)
            meta = bytearray(data[start:end])
            # main + scene ID + group count + group ID + allowOnOff
            meta[3] &= 0xbf
            boundary = [b for k,_,a,b in packets if k==2][4]
            path.write_bytes(data[:boundary]+header(3,len(meta))+meta+data[boundary:])
            self.settings.write_text('{}')
            out = self.root/name
            report = json.loads(subprocess.check_output([HERE/'mpegh3ddc',path,'--native',
                '--scene',self.settings,'--cicp','6','-o',out]))
            self.assertEqual(report['interaction']['updates'][0]['sample'],5120)
            dest = self.root/(name+'.wav')
            subprocess.check_output([sys.executable,HERE/'rerender.py',out,'--cicp','6','-o',dest])
            actual,plain = audio(out/'core-mix.wav'),audio(dest)
            np.testing.assert_array_equal(actual[:5120],plain[:5120])
            self.assertTrue(plain[5120:].any())
            self.assertFalse(actual[5120:].any())
