"""Offline gated programme loudness for fixed speaker feeds (BS.1770-5)."""
from math import log10, tan, pi
import numpy as np


def coefficients(rate):
    # High shelf and RLB high pass, bilinear transform at the output rate.
    k = tan(pi*1681.974450955533/rate)
    v = 10**(3.999843853973347/20)
    m = k/.7071752369554196
    h = m*v**.4996667741545416
    shelf = np.array([v+h+k*k,2*(k*k-v),v-h+k*k,
                      1+m+k*k,2*(k*k-1),1-m+k*k])
    k = tan(pi*38.13547087602444/rate)
    m = k/.5003270373238773
    high = [1,-2,1,1,2*(k*k-1)/(1+m+k*k),(1-m+k*k)/(1+m+k*k)]
    return np.array([shelf/shelf[3],high])


def weight(speaker):
    if speaker is None:
        return 0.
    az,el = speaker
    return 1.41 if 60<=abs(az)<=120 and abs(el)<30 else 1.


def integrated(blocks, db=0):
    power = blocks*10**(db/10)
    audible = power[power>10**((-70+.691)/10)]
    if not len(audible):
        return None
    gated = audible[audible>audible.mean()/10]
    return -.691+10*log10(gated.mean())


class Programme:
    def __init__(self, file, rate, speakers, target):
        try:
            from scipy.signal import sosfilt
        except ImportError as exc:
            raise ValueError('--target-lufs requires scipy') from exc
        if not -70<=target<=0 or rate not in (44100,48000):
            raise ValueError('expected -70..0 LUFS and 44.1 or 48 kHz')
        self.file = file
        self.target = target
        self.weights = np.array([weight(s) for s in speakers])
        self.step = rate//10
        self.sos = coefficients(rate)
        self.filter = sosfilt
        self.memory = np.zeros((2,2,len(speakers)))
        self.rest = np.empty(0)
        self.energy = []
        self.peak = 0.

    def push(self, values):
        if not len(values):
            return
        if not np.isfinite(values).all():
            raise ValueError('nonfinite programme')
        self.file.write(np.asarray(values,dtype='<f8').tobytes())
        self.peak = max(self.peak,float(np.max(np.abs(values))))
        y,self.memory = self.filter(self.sos,values,axis=0,zi=self.memory)
        energy = np.concatenate((self.rest,(y*y)@self.weights))
        end = len(energy)//self.step*self.step
        self.energy.extend(energy[:end].reshape(-1,self.step).mean(axis=1))
        self.rest = energy[end:].copy()

    def finish(self, write):
        blocks = (np.convolve(self.energy,np.full(4,.25),'valid')
                  if len(self.energy)>=4 else np.empty(0))
        before = integrated(blocks)
        limit = -1-20*log10(self.peak) if self.peak else 0.
        db = min(self.target-before,limit) if before is not None else min(0.,limit)
        self.file.seek(0)
        width = len(self.weights)
        while raw := self.file.read(8192*width*8):
            write(np.frombuffer(raw,'<f8').reshape(-1,width)*10**(db/20))
        return dict(target_lufs=self.target,input_lufs=before,
                    output_lufs=integrated(blocks,db),gain_db=db,
                    sample_peak_limited=bool(before is not None and db<self.target-before),
                    sample_peak_ceiling_dbfs=-1,blocks=len(blocks))
