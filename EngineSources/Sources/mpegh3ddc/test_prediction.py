import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
from native import decode_frames
from scalefactors import groups
from test_decoder import HERE
from test_stereo import stereo_stream
from transport import probe


def parameters(frame,fields,complex_coeff,previous,partial):
    n = (fields['max_sfb']+1)//2
    count = len(groups(fields['grouping'])) if 'grouping' in fields else 1
    mask = [not partial or (i%3!=0) for i in range(n*count)]
    flags = '0'+''.join(str(int(v)) for v in mask) if partial else '1'
    flags += str(frame%2)+str(int(complex_coeff))
    temporal = not fields['independent'] and frame%3==1
    if not fields['independent']:
        if complex_coeff:
            flags += str(int(previous))
        flags += str(int(temporal))
    for i,enabled in enumerate(mask):
        if enabled:
            flags += '100' if i%3==0 else '0'
            if complex_coeff:
                flags += '1010' if i%2==0 else '0'
    return flags


class StereoTestsPrediction(unittest.TestCase):
    def test_reference(self):
        outputs = []
        cases = [(False,False,False),(True,False,False),(True,True,False),(True,True,True)]
        for options,mixed in [(case,False) for case in cases]+[(cases[-1],True)]:
            def mode(frame):
                if mixed:
                    return {3:0,6:2,9:None}.get(frame,3)
                return 3
            with self.subTest(options=options,mixed=mixed),tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                src = root/'pred.mhas'
                src.write_bytes(stereo_stream(mode,prediction=lambda n,f:parameters(n,f,*options)))
                cfg = probe(src)['configs'][1]
                actual = np.concatenate(list(decode_frames(src,cfg)))
                backend = HERE.parents[2]/'.build/libmpegh/ia_mpeghd_testbench'
                subprocess.run([backend,f'-ifile:{src}',f'-ofile:{root}/a.wav',
                                f'-bed-pcm:{root}/bed'],capture_output=True,check=True)
                reference = np.frombuffer((root/'bed').read_bytes().split(b'\n',1)[1],'<f4')
                error = abs(actual.ravel()-reference)
                self.assertEqual(actual.shape,(12288,2))
                for i in range(2):
                    snr = 20*np.log10(np.linalg.norm(reference[i::2])/np.linalg.norm(error[i::2]))
                    self.assertGreater(snr,115)
                outputs.append(actual)
                self.assertLess(error.max(),5e-6)

        for first,second in zip(outputs,outputs[1:]):
            self.assertGreater(np.max(abs(first-second)),.001)
