import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from core import frame_prefix
from igf import models
from native import Channel,decode_frames
from samples import header
from scalefactors import read_scales
from test_decoder import HERE, SUITE
from test_scene import pack
from transport import Bits,packet_spans,probe


def constant_envelope(level,bands,age,groups=1):
    # Encode a flat envelope. Select a binary cell fully inside the final
    # arithmetic interval so arbitrary tile bits can follow it.
    lower,upper = 0,65536
    sent = 0
    origin = 0
    symbols = []
    if not age:
        symbols.extend(((0,8192,16384),int(bit)) for bit in format(level,'07b'))
        indices = [0]+[5]*(bands-2) if bands>1 else []
    else:
        indices = [1 if age==1 else 12]+[40]*(bands-1)
    if groups>1:
        indices += [1]+[40]*(bands-1)+([12]+[40]*(bands-1))*(groups-2)
    for index in indices:
        cuts,offset = models()[index]
        symbols.append((cuts,13+offset))
    for cuts,symbol in symbols:
        span = upper-lower
        lower,upper = [upper-(span*cuts[i]+16383)//16384 for i in (symbol+1,symbol)]
        while upper<=32768 or lower>=32768 or (lower>=16384 and upper<=49152):
            shift = 0 if upper<=32768 else 32768 if lower>=32768 else 16384
            origin = (origin+shift)*2
            lower,upper = 2*(lower-shift),2*(upper-shift)
            sent += 1
    return format((origin+lower+16383)//16384,f'0{sent+2}b')


def stream(level=64,whitening=2,multi=False,pair=False,variant=None):
    path = SUITE/'inp/sine_1khz_000_cicp1.mhas'
    data = path.read_bytes()
    elements = probe(path)['configs'][1]['elements']
    channel = Channel()
    cfg = pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0001 0110 11111 0000 0')
    if multi:
        cfg = pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0011 0110 10100 0111 0')
    if variant in ('tnf','inf','fdp'):
        cfg = pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0011 1110 10100 0111 0')
    if variant=='low':
        cfg = pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0011 0010 10100 0111 0')
    if variant=='after':
        cfg = pack('00001101 00011 001 00 00 000001 00000 000 00000 0 0000 0 00 0011 0111 10100 0111 0')
    if pair:
        cfg = pack('00001101 00011 001 00 00 000010 00000 000 00001 0 0000 0 01 0011 0110 10100 0111 1 0000 0')
    masks = {'joint_tnf':'10','joint_pred':'00','joint_one':'10','joint_short':'10','joint':'00','joint_ms':'10','joint_partial':'01 101010101'}
    if variant in masks:
        cfg = pack('00001101 00011 001 00 00 000010 00000 000 00001 0 0000 0 01 0011 0110 10100 0111 0 0000 0')
    if variant=='joint_tnf':
        cfg = pack('00001101 00011 001 00 00 000010 00000 000 00001 0 0000 0 01 0011 1110 10100 0111 0 0000 0')
    result = bytearray(header(1,len(cfg))+cfg)
    n = 0
    for kind,_,a,b in packet_spans(data):
        if kind!=2:
            continue
        bits = Bits(data[a:b])
        fields,_ = frame_prefix(bits,elements,None)
        prefix = bits.pos
        read_scales(bits,fields)
        pos = bits.pos
        bits.pos = prefix
        channel.decode(bits,fields)
        frame = ''.join(f'{x:08b}' for x in bits.data)[:bits.pos]
        payload = '1'
        if n in (4,6,8) and level:
            payload = '0'+format(127-level,'07b')+'01 0 11 0 '+('0','10','11')[whitening]+'0'
        if multi:
            payload = '1'
            if level and variant in ('short','joint_short') and n==1:
                payload = '0'+constant_envelope(level,3,0,4)+'0 11 10 01'
            if level and variant not in ('short','joint_short') and 3<=n<=8:
                payload = '0'+constant_envelope(level,5 if variant=='low' else 9,n-3)
                payload += ('0 11 10 01 '+('00 ' if variant=='low' else '')+'0 '+('0','10','11')[whitening]+'0') if n==3 else '11'
                if variant in ('tnf','inf','fdp','joint_tnf'):
                    payload += '1' if variant in ('tnf','joint_tnf') else '0'
            if variant in ('before','after') and 3<=n<=8:
                frame = frame[:2]+'1'+frame[3:]
                payload += '01 0 011110 0001 0 0 001'
            frame = frame[:pos]+payload+frame[pos:]
            if variant=='fdp' and 3<=n<=8 and not fields['independent']:
                start = prefix+1
                frame = frame[:start]+f'1{n*17:08b}'+frame[start+1:]
            block = pack(frame[:11]+'11010000'+frame[11:])
        else:
            block = pack(frame[:pos]+payload+frame[pos:])
        if pair:
            left = frame[3:11]+'11010000'+frame[prefix:]
            right = format(fields['global_gain']-4,'08b')+'11010000'+frame[prefix:]
            if variant=='joint_one':
                right = right[:16+pos-prefix]+'1'+frame[pos+len(payload):]
            from test_prediction import parameters
            stereo = {'ms':'10','complex':'11'+parameters(n,fields,True,True,False)}.get(variant,'00')
            if variant=='joint_pred' and 3<=n<=8:
                stereo += '11 1'+str(n%2)+str(int(n%3==1))+'100 0 0 0 0'
            elif variant=='joint_partial' and fields['sequence']==2:
                stereo += '00'
            else:
                stereo += masks.get(variant,'')
            shared = variant=='shared' and 3<=n<=8
            filters = '1 01 0 011110 0001 0 0 001' if shared else ''
            block = pack(frame[0]+('0011' if shared else '0001')+frame[11:prefix]+'1'+stereo+'0'+filters+left+right)
        result.extend(header(2,len(block))+block)
        n += 1
        if n==10:
            break
    return result


class GapTests(unittest.TestCase):
    def test_backend(self):
        cases = [(0,0,False,False),(64,2,False,False),
                                      (64,2,True,False),(64,1,True,False),
                                      (64,0,True,False),(64,2,True,True)]
        for level,white,multi,pair,variant in [(*c,None) for c in cases]+[
                (64,0,True,True,'joint_tnf'),(64,0,True,True,'joint_pred'),(64,0,True,True,'joint_one'),(64,0,True,True,'joint_short'),
                (64,2,True,True,'joint_ms'),(64,1,True,True,'joint_partial'),
                (64,0,True,True,'joint'),(64,0,True,True,'joint_ms'),(64,0,True,True,'joint_partial'),(64,0,True,True,'ms'),(64,0,True,True,'complex'),(64,0,True,True,'shared'),(32,2,True,False,'low'),(64,0,True,False,'short'),
                (64,2,True,False,'tnf'),(64,0,True,False,'tnf'),(64,0,True,False,'inf'),(64,0,True,False,'fdp'),
                (64,2,True,False,'before'),(64,2,True,False,'after')]:
            with self.subTest(variant=variant,level=level,white=white,multi=multi,pair=pair),tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                path = root/'igf.mhas'
                path.write_bytes(stream(level,white,multi,pair,variant))
                cfg = probe(path)['configs'][1]
                actual = np.concatenate(list(decode_frames(path,cfg))).ravel()
                backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
                subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                                f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
                reference = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
                self.assertEqual(actual.size,10240*(1+pair))
                if level:
                    baseline = root/'silent.mhas'
                    baseline.write_bytes(stream(0,white,multi,pair,variant))
                    plain = np.concatenate(list(decode_frames(baseline,cfg))).ravel()
                    self.assertGreater(abs(actual-plain).max(),.0001)
                self.assertGreater(20*np.log10(np.linalg.norm(reference)/np.linalg.norm(actual-reference)),115)
                np.testing.assert_allclose(actual,reference,atol=4e-6,rtol=1e-6)

    def test_tnf_effect(self):
        from collections import Counter
        from tnf import shape
        for x in (np.ones(3),np.repeat([1.,0.,2.],16)):
            np.testing.assert_array_equal(shape(x),x)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/'noise.mhas'
            def run(mode):
                path.write_bytes(stream(64,2,True,False,mode))
                stats = Counter()
                pcm = np.concatenate(list(decode_frames(path,probe(path)['configs'][1],stats)))
                self.assertEqual(stats['tnf_channel_frames'],6 if mode=='tnf' else 0)
                return pcm
            self.assertGreater(abs(run('tnf')-run('inf')).max(),.01)
