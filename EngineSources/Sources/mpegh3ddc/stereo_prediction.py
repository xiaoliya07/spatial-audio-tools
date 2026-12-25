"""Joint-stereo coefficient decoding and quadrature estimation."""
from functools import lru_cache

import numpy as np
from arithmetic import MODEL_FILE
from scalefactors import difference


@lru_cache(maxsize=1)
def kernels():
    path = MODEL_FILE.with_name('mdst.bin')
    if not path.exists() or path.stat().st_size!=560:
        raise ValueError("missing MDST data, run script/build_mpegh.sh")
    bank = np.fromfile(path,dtype='=f4')
    if not np.isfinite(bank).all():
        raise ValueError('invalid MDST filter')
    return bank[:112].reshape(4,2,2,7),bank[112:].reshape(2,2,7)


def quadrature(real, previous, sequence, old_shape, shape):
    current,history = kernels()
    kernel = current[(0,1,0,2,3)[sequence],old_shape,shape]
    tail = history[old_shape,int(sequence in (3,4))]
    frames = real.reshape(8 if sequence==2 else 1,-1)
    result = np.empty_like(frames)
    for i,window in enumerate(frames):
        result[i] = np.convolve(np.pad(window,3,mode='symmetric'),kernel,'valid')
        if previous is not None:
            delayed = np.convolve(np.pad(previous,3,mode='symmetric'),tail,'valid')
            delayed[::2] *= -1
            result[i] += delayed
        previous = window
    return result.ravel()


class StereoPrediction:
    def __init__(self):
        self.coefficients = {}
        self.saved = np.zeros((2,1024),dtype=np.float32)

    def read(self,bits,independent,sizes,ends,bands,igf_start=None):
        origin = igf_start or 0
        count = (bands-origin+1)//2
        full = bits.read(1)
        flags = [[full or bits.read(1) for _ in range(count)] for size in sizes]
        self.sign = 1-2*bits.read(1)
        self.complex = igf_start is None and bool(bits.read(1))
        self.use_previous = self.complex and not independent and bits.read(1)
        temporal = not independent and bits.read(1)
        self.enabled = np.zeros(1024,dtype=bool)
        self.alpha = np.zeros((2,1024),dtype=np.float32)
        first = 0
        for size,row in zip(sizes,flags):
            current = {}
            for k,enabled in enumerate(row):
                if not enabled:
                    continue
                base = self.coefficients.get(k,(0,0)) if temporal else current.get(k-1,(0,0))
                re = base[0]-difference(bits)
                im = base[1]-difference(bits) if self.complex else 0
                current[k] = re,im
                band = origin+2*k
                start = ends[band-1] if band else 0
                stop = ends[min(band+2,bands)-1]
                for w in range(first,first+size):
                    offset = w*ends[-1]
                    region = slice(offset+start,offset+stop)
                    self.enabled[region] = True
                    self.alpha[:,region] = np.array([[re],[im]],dtype=np.float32)*.1
            self.coefficients = current
            first += size

    def restore(self,left,right,fields,old_shape):
        used = self.enabled
        residual = right-self.alpha[0]*left
        if self.complex:
            mix = np.where(used,left,.5*(left+self.sign*right))
            previous = None
            if self.use_previous:
                n = 128 if fields['sequence']==2 else 1024
                previous = .5*(self.saved[0,-n:]+self.sign*self.saved[1,-n:])
            imag = quadrature(mix,previous,fields['effective_sequence'],old_shape,fields['shape'])
            residual -= self.alpha[1]*imag
        right[used] = self.sign*(left[used]-residual[used])
        left[used] += residual[used]

    def remember(self,left,right,fields):
        short = [f['sequence']==2 for f in fields]
        n = 128 if short[0] else 1024
        if short[0]!=short[1]:
            self.saved.fill(0)
        else:
            self.saved[0,-n:] = left[-n:]
            self.saved[1,-n:] = right[-n:]
