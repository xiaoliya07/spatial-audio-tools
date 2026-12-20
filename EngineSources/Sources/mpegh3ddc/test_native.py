import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from arithmetic import Spectrum
from core import Scanner, frame_prefix
from native import decode_frames
from quantization import records
from scalefactors import read_scales
from test_decoder import HERE, SUITE, audio
from transport import Bits, packet_spans, probe


class NativeTests(unittest.TestCase):
    def test_integer_spectra(self):
        path = SUITE/'inp/sine_1khz_cicp6.mhas'
        data = path.read_bytes()
        cfg = probe(path)['configs'][1]
        scan = Scanner(cfg)
        decoder = Spectrum()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
            subprocess.run([backend,f'-ifile:{path}',f'-ofile:{root}/a.wav',
                            f'-quantized:{root}/q'],capture_output=True,check=True)
            reference = records(root/'q',469,1)
            count = 0
            for kind,_,a,b in packet_spans(data):
                if kind!=2:
                    continue
                bits = Bits(data[a:b])
                fields,_ = frame_prefix(bits,scan.elements,scan.decoder)
                codes = decoder.frame(bits,fields,read_scales(bits,fields))
                np.testing.assert_array_equal(codes,reference[count,0]['codes'])
                count += 1
            self.assertEqual(count,469)

    def test_native_audio(self):
        files = sorted((SUITE/'inp').glob('*.m*'))
        self.assertEqual(len(files),8)
        for path in files:
            with self.subTest(source=path.name),tempfile.TemporaryDirectory() as tmp:
                parent = Path(tmp)
                direct,reference = parent/'direct',parent/'reference'
                cmd = [HERE/'mpegh3ddc',path,'--cicp','19']
                result = json.loads(subprocess.check_output(
                    cmd+(['--native','--backend',parent/'missing'] if path.suffix=='.mhas' else [])+['-o',direct]))
                subprocess.check_output(cmd+['--render-core','-o',reference])
                self.assertEqual(result['backend'],'mpegh3ddc')
                self.assertFalse((direct/'decode.log').exists())
                self.assertEqual(result['core_samples'],469*1024)
                self.assertEqual(result['objects'],int('_000_' not in path.name))
                name = 'objects.f32' if result['objects'] else 'bed.pcm'
                def raw(folder):
                    data = (folder/name).read_bytes()
                    if name=='bed.pcm':
                        data = data.split(b'\n',1)[1]
                    return np.frombuffer(data,'<f4').astype(float)
                x,y = raw(direct),raw(reference)
                self.assertEqual(x.shape,(480256,))
                self.assertLess(np.max(np.abs(x-y)),2e-6)
                self.assertGreater(20*np.log10(np.linalg.norm(y)/np.linalg.norm(x-y)),120)
                mix = audio(direct/'core-mix.wav')
                self.assertEqual(mix.shape,(480256,12,3))
                self.assertTrue(mix.any())
                self.assertFalse(mix[:,3].any())

    def test_short_payload(self):
        path = SUITE/'inp/sine_1khz_cicp6.mhas'
        data = path.read_bytes()
        cfg = probe(path)['configs'][1]
        _,_,a,b = next(t for t in packet_spans(data) if t[0]==2)
        with tempfile.TemporaryDirectory() as tmp:
            short = Path(tmp)/'short.mhas'
            short.write_bytes(data[:a-2]+(0x4800+b-a-1).to_bytes(2,'big')+data[a:b-1])
            with self.assertRaises(ValueError):
                list(decode_frames(short,cfg))

    def test_two_objects(self):
        # Repacketize actual single-channel elements with opposite positions.
        # Lower the second global gain by four steps for exactly half amplitude.
        from samples import header
        from test_scene import pack
        from native import Channel
        path = SUITE/'inp/sine_1khz_000_cicp1.mhas'
        data = path.read_bytes()
        cfg = probe(path)['configs'][1]
        scan = Scanner(cfg)
        ch = Channel()
        config = pack("""
            00001101 00011 001 00 00 000110 00000 001 00001
            0010 0 11 0101 0001 0 0 11001000
            00 0000 00 0000 0
        """)
        stream = bytearray(b'\xc0\x01\xa5'+header(1,len(config))+config)
        meta = pack('1 00 00010100 11101100 1 000000 1 0011 1 0100000 1 0000000')
        prefix = f'10{len(meta):08b}'+''.join(f'{v:08b}' for v in meta)
        written = 0
        for kind,_,a,b in packet_spans(data):
            if kind!=2:
                continue
            bits = Bits(data[a:b])
            fields,_ = frame_prefix(bits,scan.elements,scan.decoder)
            ch.decode(bits,fields)
            original = ''.join(f'{v:08b}' for v in data[a:b])[:bits.pos]
            reduced = original[1:3]+format(fields['global_gain']-4,'08b')+original[11:]
            frame = pack(original[0]+prefix+original[1:]+reduced)
            stream.extend(header(2,len(frame))+frame)
            written += 1
            if written==6:
                break
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp)/'two.mhas'
            source.write_bytes(stream)
            target = Path(tmp)/'audio'
            result = json.loads(subprocess.check_output(
                [HERE/'mpegh3ddc',source,'--native','-o',target]))
            self.assertEqual(result['objects'],2)
            raw = np.fromfile(target/'objects.f32','<f4').reshape(-1,2)
            self.assertEqual(raw.shape,(6144,2))
            self.assertTrue(np.any(raw[:,0]))
            np.testing.assert_allclose(raw[:,0],raw[:,1]*2,atol=1e-7)
            mix = audio(target/'core-mix.wav')
            for i in (0,1):
                np.testing.assert_array_equal(mix[:,i],audio(target/f'object-{i+1:03}.wav')[:,0])
            self.assertFalse(mix[:,2:].any())
