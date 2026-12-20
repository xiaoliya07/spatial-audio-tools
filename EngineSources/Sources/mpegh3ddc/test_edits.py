import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

import numpy as np
from edits import plan, read_edits
from render import render, layouts
from transport import boxes, probe
from test_decoder import audio, HERE, SUITE


class EditTests(unittest.TestCase):
    def test_mp4_native_and_rerender(self):
        original = SUITE/'inp/sine_1khz_000_cicp1.mp4'
        with self.assertRaisesRegex(ValueError,'edit rate'):
            plan(probe(original)['track_timing'],48000,469)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'trim.mp4'
            data = bytearray(original.read_bytes())
            struct.pack_into('>Iii',data,data.index(b'elst')+12,16381,1600,65536)
            path.write_bytes(data)
            for name,options in [('raw',[]),('edited',['--apply-edits'])]:
                result = json.loads(subprocess.check_output(
                    [sys.executable,HERE/'mpegh3ddc',path,'--native','--cicp','1','-o',root/name,*options]))
            self.assertEqual(result['presentation_samples'],16381)
            expected = audio(root/'raw/core-mix.wav')[1600:17981]
            np.testing.assert_array_equal(audio(root/'edited/core-mix.wav'),expected)
            subprocess.check_output([sys.executable,HERE/'rerender.py',root/'edited','--cicp','1',
                                     '-o',root/'again.wav'])
            np.testing.assert_array_equal(audio(root/'again.wav'),expected)

    def test_wide_clocks(self):
        def box(tag,payload):
            return struct.pack('>I4s',8+len(payload),tag)+payload
        def header(tag,rate):
            return box(tag,struct.pack('>IQQIQ',1<<24,0,0,rate,0))
        entries = [(2,-1),(2,4),(2,8)]
        elst = box(b'elst',struct.pack('>II',1<<24,3)+b''.join(
            struct.pack('>Qqi',d,t,65536) for d,t in entries))
        parts = [header(b'mvhd',1000),box(b'edts',elst),header(b'mdhd',44100),
                 struct.pack('>IIII',0,1,1,1024)]
        ends = np.cumsum([0]+list(map(len,parts))).tolist()
        movie,track,media,stts = zip(ends,ends[1:])
        timing = read_edits(b''.join(parts),movie,track,media,{b'stts':stts},boxes)
        spans = plan(timing,44100,1)
        self.assertEqual([s['source'] for s in spans],[None,4,8])
        self.assertEqual([s['output'] for s in spans],[0,88,176])
        self.assertEqual([s['length'] for s in spans],[88,88,89])
        timing['edits'][2]['media_time'] = 1020
        with self.assertRaisesRegex(ValueError,'outside'):
            plan(timing,44100,1)

    def test_object_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'timeline.csv').write_text('BED,0\nMPEGH-OAM,2,48000,1\n'
                '0,1,30,0,1,1,1,0,0,0\n8,1,-30,0,1,1,1,0,0,0\n')
            np.linspace(0,.5,16,dtype='<f4').tofile(root/'objects.f32')
            cfg = dict(signal_groups=[dict(kind='objects',count=1)],declared_objects=1)
            render(root,cfg,layouts[2])
            files = [root/name for name in ('core-mix.wav','objects-rendered.wav','object-001.wav')]
            raw = [audio(p) for p in files]
            spans = [dict(source=None,length=2),dict(source=6,length=7),dict(source=3,length=5)]
            render(root,cfg,layouts[2],spans=spans)
            for p,x in zip(files,raw):
                expected = np.concatenate([np.zeros_like(x[:2]),x[6:13],x[3:8]])
                np.testing.assert_array_equal(audio(p),expected)
