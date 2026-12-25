import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import numpy as np

import hoa
from core import frame_prefix
from native import Channel, decode_frames
from render import layouts
from samples import header
from test_decoder import HERE, SUITE, audio
from test_scene import pack
from transport import Bits,packet_spans,probe


def stream(frames=12,dynamic=False,order=1,directions=None):
    source = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    raw = source.read_bytes()
    elements = probe(source)['configs'][1]['elements']
    channel = Channel()
    count = (order+1)**2
    vq = (count.bit_length()-1).bit_length()
    bias = (3*count//2-1).bit_length()
    gain = format(bias,f'0{(bias+3).bit_length()}b')
    minimum = format(order+1,'03b')+('00000' if order==6 else '')
    info = pack(f'{order:03b} 0 0 '+minimum+' 1 000 0 00 011 00 '+'0'*vq+'0'*(order==1)+' 00 0000 00 00')
    if directions:
        count = 1+len(directions[0])
        diff = format(order,f'0{order.bit_length()}b')
        info = pack(f'{order:03b} 0 0 001 1 000 0 00 011 00 '+diff+'0'*vq+' 00 0000 00 00')
        trajectory = iter(directions)
    size = format(count-1,'05b') if count<32 else '11111'+format(count-32,'08b')
    element_count = format(count,'04b') if count<15 else '1111'+format(count-15,'08b')
    config = pack('00001110 00011 001 00 00 000110 00000 011 '+size+element_count+'0 '
                  '11 0111 '+format(len(info),'04b')+'0 0 '+''.join(f'{x:08b}' for x in info)+' 00 0000'*count+'0')
    result = bytearray(header(1,len(config))+config)
    for kind,_,a,b in packet_spans(raw):
        if kind!=2:
            continue
        bits = Bits(raw[a:b])
        fields,_ = frame_prefix(bits,elements,None)
        channel.decode(bits,fields)
        data = ''.join(f'{x:08b}' for x in raw[a:b])[:bits.pos]
        control = pack('1'+(gain+'10')*count if fields['independent'] else '0'+'10'*count)
        if directions:
            values = next(trajectory)
            bits_gain = (gain if fields['independent'] else '')+'10'
            rows = ''.join((d if isinstance(d,str) else '11' if d is None else f'00{d:010b}')+bits_gain for d in values)
            control = pack(data[0]+rows+bits_gain+('0' if any(isinstance(d,int) for d in values) else ''))
        if dynamic and frames in (8,6):
            control = pack('0 0010 011 0011 010' if frames==8 else '0 010 0011 011 0010')
        prefix = data[0]+'10'+format(len(control),'08b')+''.join(f'{x:08b}' for x in control)
        body = ''.join(data[1:3]+format(fields['global_gain']-24-4*(i%7),'08b')+data[11:] for i in range(count))
        block = pack(prefix+body)
        result.extend(header(2,len(block))+block)
        frames -= 1
        if not frames:
            return result


REFERENCE = HERE.parents[2]/'.build/libmpegh/hoa_reference'


class AmbientTests(unittest.TestCase):
    def test_modes(self):
        az,el = np.deg2rad([[0,90,0],[0,0,90]])
        expected = np.eye(3)[:,[1,2,0]]*np.sqrt(3)
        np.testing.assert_allclose(hoa.basis(1,az,np.sin(el))[:,1:],expected,atol=1e-14)
        for order in range(7):
            y = hoa.basis(order,az,np.sin(el))
            np.testing.assert_allclose((y*y).sum(axis=1),(order+1)**2)
            for speakers in layouts.values():
                matrix = hoa.speaker_matrix(order,speakers)
                self.assertAlmostEqual(np.linalg.norm(matrix),1)
                for i,axis in enumerate(speakers):
                    if axis is None:
                        self.assertFalse(matrix[:,i].any())

    def test_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'test.mhas'
            path.write_bytes(stream(dynamic=True))
            out = root/'native'
            report = json.loads(subprocess.check_output(
                [sys.executable,HERE/'mpegh3ddc',path,'--native','--cicp','6','-o',out]))
            self.assertEqual(report['hoa_coefficients'],4)
            self.assertEqual(report['objects'],0)
            self.assertEqual((out/'hoa.f32').stat().st_size,12*1024*4*4)
            mix = audio(out/'core-mix.wav')
            self.assertTrue(mix.any())
            self.assertFalse(mix[:,3].any())
            subprocess.check_output([sys.executable,HERE/'rerender.py',out,'--cicp','19','-o',root/'new.wav'])
            new = audio(root/'new.wav')
            self.assertEqual(new.shape,(12288,12,3))
            self.assertTrue(new[:,8:].any())
            self.assertFalse(new[:,3].any())

    def test_high_orders(self):
        for order in (4,5,6):
            with tempfile.TemporaryDirectory() as tmp:
                p = Path(tmp)/'field.mhas'
                p.write_bytes(stream(3,order=order))
                cfg = probe(p)['configs'][1]
                x = np.array(list(decode_frames(p,cfg)))
                self.assertEqual(x.shape,(3,1024,(order+1)**2))
                self.assertTrue(np.isfinite(x).all() and x.any())
                cfg['elements'][0]['hoa']['minimum'] -= 1
                with self.assertRaisesRegex(ValueError,'ambient'):
                    hoa.profile(cfg)

    @unittest.skipUnless(REFERENCE.exists(),'run bash build_hoa_probe.sh for reference HOA')
    def test_coefficients(self):
        cases = [(order,None) for order in (1,2,3)]
        cases.extend((2,d) for d in ([[10]]*12,[[10],[10],[10],[900],[1],[500]]*2,
                                      [[10,400],[800,500],[90,50]]*4,[[10],[10],[10],[0],[0],[500]]*2))
        cases.extend((2,d) for d in (
            [['1000111']]+[['100']]*11,
            [['1000001']]+[['100']]*3+[['101']]+[[500]]*7,
            [['1000001',400]]+[['100',500]]*11,
            [['1000001']]+[['100']]*3+[['101'],['101111']]+[['100']]*6,
            [['1000001','1000111']]+[['100','100']]*11))
        for order,directions in cases:
            with self.subTest(order=order,directions=directions),tempfile.TemporaryDirectory() as tmp:
                p = Path(tmp)/'field.mhas'
                p.write_bytes(stream(order=order,dynamic=order==1,directions=directions))
                x = np.array(list(decode_frames(p,probe(p)['configs'][1])))
                subprocess.run([REFERENCE,f'-ifile:{p}',f'-ofile:{tmp}/ref.wav','-cicp:6'],
                               cwd=tmp,capture_output=True,check=True)
                y = np.fromfile(Path(tmp)/'field.raw','<f4').reshape(12,-1,1024).transpose(0,2,1)/32768
                np.testing.assert_allclose(x,y,atol=3e-7)
                self.assertGreater(20*np.log10(np.linalg.norm(y)/np.linalg.norm(x-y)),115)

    def test_combined_render(self):
        from render import render
        from objects import pcm24
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            path = folder/'test.mhas'
            path.write_bytes(stream(3))
            cfg = probe(path)['configs'][1]
            cfg['signal_groups'][:0] = [dict(kind='channels',count=1,layout=dict(reference_cicp=1)),
                                        dict(kind='objects',count=1)]
            cfg.update(declared_objects=1,transport_signals=6)
            cfg['signal_groups'][-1]['first_signal'] = 2
            signals = np.zeros((1024,6),dtype='<f4')
            signals[5,0] = signals[8,1] = signals[11,2] = .125
            signals[17,[0,1,2]] = .125
            (folder/'bed.pcm').write_bytes(b'BED1,48000,1\n'+signals[:,0].tobytes())
            signals[:,1].tofile(folder/'objects.f32')
            signals[:,2:].tofile(folder/'hoa.f32')
            (folder/'timeline.csv').write_text('BED,1\nMPEGH-OAM,2,48000,1\n0,1,30,0,1,1,1,0,0,0\n')
            render(folder,cfg,layouts[6])
            expected = signals[:,2:]@hoa.speaker_matrix(1,layouts[6])
            expected[:,2] += signals[:,0]
            expected[:,0] += signals[:,1]
            self.assertEqual(audio(folder/'core-mix.wav').tobytes(),pcm24(expected))
            self.assertEqual(audio(folder/'object-001.wav').tobytes(),pcm24(signals[:,1]))

    def test_directional_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root/'directions.mhas'
            path.write_bytes(stream(order=2,directions=[[1],[900]]*6))
            out = root/'native'
            report = json.loads(subprocess.check_output(
                [sys.executable,HERE/'mpegh3ddc',path,'--native','--cicp','19','-o',out]))
            self.assertEqual(report['hoa_coefficients'],9)
            self.assertEqual(report['spectral_values'],12*1024*2)
            self.assertEqual(report['bed_channels'],0)
            self.assertEqual((out/'hoa.f32').stat().st_size,12*1024*9*4)
            self.assertTrue(audio(out/'core-mix.wav')[:,8:].any())
            for invalid in (901,None):
                path.write_bytes(stream(order=2,directions=[[invalid]]*12))
                self.assertIn('HOA',probe(path)['core']['limit'])

    def test_assignment_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/'switch.mhas'
            # ACN 2 is released on frame 4. ACN 8 becomes active on frame 5.
            trajectory = [['1000001']]+[['100']]*3+[['101'],['101111']]+[['100']]*6
            path.write_bytes(stream(order=2,directions=trajectory))
            report = probe(path)
            self.assertEqual(report['core']['frames'],12)
            cfg = report['configs'][1]
            a = np.array(list(decode_frames(path,cfg)))
            b = np.array(list(decode_frames(path,cfg)))
            np.testing.assert_array_equal(a,b)
            self.assertTrue(a[4,:,2].any() and a[5,:,8].any())
            self.assertFalse(a[:5,:,8].any() or a[5:,:,2].any())
            self.assertFalse(a[:,:,[1,3,4,5,6,7]].any())

    def test_assignment_errors(self):
        info = dict(order=2,minimum=0,transport=2,transmitted_order=1,max_gain=3)
        for payload,reason in [('1101100','transition'),('1100011','coefficient'),
                               ('0100','history')]:
            with self.assertRaisesRegex(ValueError,reason):
                hoa.frame(Bits(pack(payload)),info,{})
        info['transport'] = 3
        with self.assertRaisesRegex(ValueError,'duplicate'):
            hoa.frame(Bits(pack('1 10 00 01 100 10 10 00 01')),info,{})
