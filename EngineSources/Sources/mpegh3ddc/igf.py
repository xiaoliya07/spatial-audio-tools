"""Intelligent gap filling for individual and paired FD spectra."""
from bisect import bisect_left
from functools import lru_cache
import numpy as np
from tnf import shape
from arithmetic import Interval, MODEL_FILE
from scalefactors import boundaries


@lru_cache(maxsize=1)
def models():
    path = MODEL_FILE.with_name('igf.bin')
    if not path.exists() or path.stat().st_size!=3636:
        raise ValueError('missing IGF tables, run script/build_mpegh.sh')
    words = np.fromfile(path,dtype='=i2').astype(int)
    rows = words[:1755].reshape(65,27)
    if np.any(rows[:,-1]) or np.any(np.diff(rows,axis=1)>=0) or np.any(rows[:,0]>=16384):
        raise ValueError('invalid IGF models')
    return [(tuple([0]+(16384-row).tolist()),offset)
            for row,offset in zip(rows,[2,-4]+words[1755:].tolist())]


def unsigned(decoder,width):
    value = 0
    for _ in range(width):
        value = value*2+decoder.symbol((0,8192,16384))
    return value


def residual(decoder,index):
    model,offset = models()[index]
    delta = decoder.symbol(model)-13
    if abs(delta)==13:
        extra = unsigned(decoder,4)
        if extra==15:
            extra += unsigned(decoder,7)
        delta += extra if delta>0 else -extra
    return delta-offset


def context(delta):
    return max(0,min(6,delta+3))


class Envelope:
    def __init__(self):
        self.last = None
        self.prior = None

    def group(self,decoder,count):
        old = self.last
        row = []
        for i in range(count):
            if old is None:
                if not i:
                    row.append(unsigned(decoder,7))
                    continue
                prediction = row[-1]
                model = 0 if i==1 else 2+context(row[-1]-row[-2])
            elif not i:
                prediction = old[0]
                model = 1 if self.prior is None else 9+context(old[0]-self.prior)
            else:
                change = row[-1]-old[i-1]
                prediction = old[i]+change
                model = 16+7*context(change)+context(old[i]-old[i-1])
            row.append(prediction+residual(decoder,model))
        self.prior = old[0] if old else None
        self.last = row
        return row


class Grid:
    def __init__(self,config,short,rate):
        long = (0,)+boundaries(False)
        start = min(11+config['start'],len(long)-6)
        span = len(long)-2-start
        stop = len(long)-1 if config['stop']==15 else start+max(1,span*(config['stop']+2)//16)
        edges = (0,)+boundaries(short)
        if short:
            start,stop = (bisect_left(edges,long[i]//8) for i in (start,stop))
        self.start,self.stop = start,stop
        self.low = edges[start]
        self.high = edges[stop]
        self.minimum = 2*((edges[-1]*2250//rate+1)//2)
        stride = 1 if short or config['high_resolution'] else 2
        self.bands = [(edges[i],edges[min(i+stride,stop)]) for i in range(start,stop,stride)]
        self.tiles = []
        if self.low<=self.minimum:
            return
        cursor = start
        quarter = max(2,(self.high-self.low)//4)
        while cursor<stop:
            end = min(stop,bisect_left(edges,edges[cursor]+quarter))
            if len(self.tiles)==3:
                end = stop
            elif not config['high_resolution'] and (end-start)%2 and end-cursor>1:
                end -= 1
            self.tiles.append((edges[cursor],edges[end]))
            cursor = end

    def source(self,tile,choice):
        begin,end = tile
        shift = (end-begin)*(5-choice)//2+begin-self.low
        source = np.arange(begin,end)-(shift+shift%2)
        return np.where(source<self.minimum,
                        self.minimum+np.arange(begin,end)%(self.low-self.minimum),source)


class GapFill:
    def __init__(self,config,rate):
        self.config = config
        self.grids = [Grid(config,short,rate) for short in (False,True)]
        self.short = None
        self.reset()

    def reset(self):
        self.envelope = Envelope()
        self.choices = [3]*4
        self.whitening = [0]*4
        self.levels = []
        self.tnf = False

    def read(self,bits,fields,lengths):
        short = fields['sequence']==2
        if fields['independent'] or short!=self.short:
            self.envelope = Envelope()
        self.short = short
        self.grid = grid = self.grids[short]
        if bits.read(1):
            self.reset()
            return
        if not grid.tiles:
            raise ValueError('invalid active IGF frequency range')
        decoder = Interval(bits)
        rows = [self.envelope.group(decoder,len(grid.bands)) for _ in lengths]
        decoder.finish()
        if not any(any(row) for row in rows):
            raise ValueError('empty active IGF envelope')
        self.lengths = lengths
        self.levels = np.exp2(np.array(rows)*(.25 if self.config['high_resolution'] else .5))
        if not np.isfinite(self.levels).all():
            raise ValueError('invalid IGF energy')
        n = len(grid.tiles)
        if fields['independent'] or not bits.read(1):
            self.choices[:n] = [bits.read(2) for _ in grid.tiles]
        self.choices[n:] = [3]*(4-n)
        if self.config['whitening'] and not short:
            if fields['independent'] or not bits.read(1):
                def level():
                    return 1+bits.read(1) if bits.read(1) else 0
                first = level()
                self.whitening[:n] = [first]+[level() for _ in range(n-1)] if bits.read(1) else [first]*n
            self.whitening[n:] = [0]*(4-n)
        else:
            self.whitening = [0]*4
        self.tnf = self.config['enf'] and not short and bool(bits.read(1))
        fields['igf_tnf'] = self.tnf
        fields['igf_active'] = True

    def candidates(self,lines,noise,sources=None,joint=False):
        grid = self.grid
        windows = lines.reshape(-1,128 if self.short else 1024)
        content = np.zeros_like(windows)
        for i,tile in enumerate(grid.tiles):
            choice,level = self.choices[i],self.whitening[i]
            original = windows if sources is None else sources[i].reshape(windows.shape)
            a,b = tile
            idx = grid.source(tile,choice)
            values = original[:,idx]
            if self.config['whitening'] and not self.short and level==0:
                power = np.convolve(original[0,:grid.low]**2,np.ones(7),'valid')+.001
                exponent = np.floor(np.log2(power[np.minimum(idx-3,len(power)-1)]))
                values = values*np.exp2(21-exponent/2)
            elif level==2:
                holes = np.ones_like(values,dtype=bool) if joint else windows[:,a:b]==0
                values[holes] = [noise.sign()*2097152 for _ in range(int(holes.sum()))]
            content[:,a:b] = values
        return content

    def apply(self,lines,noise,sources=None):
        self.merge(lines,self.candidates(lines,noise,sources))

    def merge(self,lines,content,joint=False):
        grid = self.grid
        windows = lines.reshape(content.shape)
        holes_before = lines[grid.low:grid.high]==0 if self.tnf else None
        cursor = 0
        for size,targets in zip(self.lengths,self.levels):
            for (a,b),target in zip(grid.bands,targets):
                band = windows[cursor:cursor+size,a:b]
                missing = band==0
                candidate = content[cursor:cursor+size,a:b]
                patch = candidate[missing]
                energy = float(patch@patch)
                deficit = target**2*band.size-np.sum(band**2)
                gain = min(10,np.sqrt(deficit/energy)) if deficit>0 and energy>0 else 0.
                if joint:
                    candidate *= gain
                    band[missing] = candidate[missing]
                elif self.tnf:
                    candidate *= gain
                else:
                    band[missing] = patch*gain
            cursor += size
        if self.tnf and not joint:
            filtered = shape(content[0,grid.low:grid.high])
            lines[grid.low:grid.high][holes_before] = filtered[holes_before]
