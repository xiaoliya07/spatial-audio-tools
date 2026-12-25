"""Two-frame harmonic prediction for 1024-line FD audio at 44.1/48 kHz."""
from functools import lru_cache
import numpy as np
from arithmetic import MODEL_FILE

WIDTH = 132
MAGNITUDE = np.rint(64*np.arange(182,dtype=float)**(4/3)).astype(np.int64)
SCALE = np.rint(np.exp2((np.arange(256)-120)/4)).clip(max=65536).astype(np.int64)
SCALE[:121] = 0


@lru_cache(maxsize=1)
def tables():
    path = MODEL_FILE.with_name('fdp.bin')
    if not path.exists() or path.stat().st_size!=516:
        raise ValueError('missing or invalid FDP data, run script/build_mpegh.sh')
    values = np.fromfile(path,dtype='=u2')
    return values[:129].astype(np.int64),values[129:].view('=i2').astype(np.int64)


@lru_cache(maxsize=256)
def weights(index):
    first,second = tables()
    # Harmonic centres are displaced half a bin from the MDCT grid.
    step = round(894*256/(298-index))
    grid = 256*np.arange(WIDTH)+128
    harmonic = (grid+step//2)//step
    centre = harmonic*step-128
    phase = np.abs((centre+128)%256-128)
    valid = (harmonic>0) & (np.abs(centre+128-grid)<384)
    polarity = np.where((centre//256)%2,1,-1)
    return valid*polarity*first[phase],valid*second[phase]


class Predictor:
    def __init__(self):
        self.recent = np.zeros(WIDTH,dtype=np.int64)
        self.older = np.zeros_like(self.recent)

    def restore(self, lines, codes, side, fields):
        _,ends,active,scales = side
        if fields['independent'] or fields['sequence']==2 or not active:
            self.recent.fill(0)
            self.older.fill(0)
        if fields['sequence']==2 or not active:
            return
        width = min(ends[active-1],WIDTH)
        # History is quantized separately from the floating synthesis path.
        bands = np.searchsorted(ends,np.arange(width),side='right')
        factors = SCALE[np.asarray(scales)[bands]]
        q = np.asarray(codes[:width],dtype=np.int64)
        amplitude = MAGNITUDE[np.minimum(abs(q),181)]
        current = np.sign(q)*((amplitude*factors+512)//1024)
        if 'fdp_spacing' in fields and ends[active-1]>WIDTH:
            a,b = weights(fields['fdp_spacing'])
            total = self.recent*a+self.older*b
            prediction = np.sign(total)*((abs(total)+16384)//32768)
            lines[:WIDTH] += 512*prediction
            current += prediction
        self.older,self.recent = self.recent,self.older
        self.recent[:width] = np.clip(current,-31775,31775)
        self.older[width:] = 0
        self.recent[width:] = 0
