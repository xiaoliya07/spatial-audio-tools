"""USAC pair arithmetic decoding with a half-open integer interval."""
from bisect import bisect_left, bisect_right
from functools import lru_cache
from pathlib import Path
from struct import Struct

import sys
MODEL_FILE = (Path(sys._MEIPASS)/'usac-models.bin' if getattr(sys,'frozen',False)
              else Path(__file__).resolve().parents[3]/'.build/libmpegh/usac-models.bin')


class Models:
    def __init__(self, path=MODEL_FILE):
        if not path.exists():
            raise ValueError("missing probability data, run script/build_mpegh.sh")
        data = path.read_bytes()
        if len(data)!=7394:
            raise ValueError("incorrect probability file size")
        pos = 0

        def take(fmt):
            nonlocal pos
            record = Struct('='+fmt)
            result = record.unpack_from(data,pos)
            pos += record.size
            return result

        self.keys = take('742I')
        self.gaps = take('742H')
        self.hits = take('742B')
        if (not all(a<b for a,b in zip(self.keys,self.keys[1:]))
                or max(self.gaps+self.hits)>=64 or self.keys[-1]<0xfffff):
            raise ValueError("invalid arithmetic model index")

        def cuts(size):
            values = tuple(16384-x for x in take(f'{size}H'))
            if values[-1]!=16384 or not all(a<b for a,b in zip((0,)+values,values)):
                raise ValueError("invalid arithmetic probabilities")
            return (0,)+values

        self.major = [cuts(17) for _ in range(64)]
        self.minor = [cuts(4) for _ in range(3)]

    @lru_cache(maxsize=8192)
    def model(self,key):
        index = bisect_left(self.keys,key)
        return self.major[self.hits[index] if key==self.keys[index] else self.gaps[index]]


class Interval:
    def __init__(self,bits):
        self.bits = bits
        self.cursor = bits.pos
        self.left,self.right = 0,65536
        self.point = 0
        for _ in range(16):
            self.shift()

    def shift(self):
        byte = self.cursor>>3
        bit = 0
        if byte < len(self.bits.data):
            bit = (self.bits.data[byte] >> (7-self.cursor%8)) & 1
        self.point = self.point*2+bit
        self.cursor += 1

    def symbol(self,cuts):
        span = self.right-self.left
        rank = ((self.right-1-self.point)<<14)//span
        symbol = bisect_right(cuts,rank)-1
        top = self.right
        self.left = top - ((span*cuts[symbol+1]+16383)>>14)
        self.right = top - ((span*cuts[symbol]+16383)>>14)
        while True:
            if self.right<=32768:
                base = 0
            elif self.left>=32768:
                base = 32768
            elif self.left>=16384 and self.right<=49152:
                base = 16384
            else:
                return symbol
            self.left = (self.left-base)*2
            self.right = (self.right-base)*2
            self.point -= base
            self.shift()

    def finish(self):
        # Two termination bits belong to the interval, the rest is lookahead.
        self.bits.pos = self.cursor-14
        if self.bits.pos>len(self.bits.data)*8:
            raise ValueError("truncated arithmetic payload")


@lru_cache(maxsize=1)
def shared_models():
    return Models()


@lru_cache(maxsize=1)
def accelerated():
    import ctypes as c
    model = shared_models()
    flat = model.keys + model.gaps + model.hits + sum(model.major + model.minor, ())
    tables = (c.c_uint32 * len(flat))(*flat)
    window = c.CDLL(str(MODEL_FILE.with_name('mh_window.dylib'))).mh_window
    window.argtypes = [c.c_char_p,c.c_int,c.c_int,c.c_void_p,c.c_char_p,c.c_void_p,c.c_void_p,c.c_int]
    return window,tables


class Spectrum:
    def __init__(self):
        self.models = shared_models()
        self.history = []

    def pair(self, interval, context):
        for depth in range(30):
            model = self.models.model(context | (min(depth,7)<<17))
            symbol = interval.symbol(model)
            if symbol != 16:
                break
        else:
            raise ValueError("excessive spectral escape depth")
        if depth and not symbol:
            return None
        x,y = symbol%4,symbol//4
        for _ in range(depth):
            split = 1 if not x else (0 if not y else 2)
            digit = interval.symbol(self.models.minor[split])
            x,y = x*2+(digit%2), y*2+(digit//2)
        return x,y

    def window(self,bits,pairs,active):
        old = [0]+self.history+[0]
        self.history = [1]*pairs
        result = [0]*(2*pairs)
        if not active:
            return result
        if getattr(sys,'frozen',False):
            import ctypes as c
            if not 0 < active <= pairs <= 512 or len(old)!=pairs+2:
                raise ValueError("invalid spectrum dimensions")
            window,tables = accelerated()
            history = (c.c_uint8*pairs)(*self.history)
            output = (c.c_int32*(2*pairs))()
            end = window(bits.data,len(bits.data),bits.pos,tables,bytes(old),history,output,active)
            if end < 0:
                raise ValueError("invalid arithmetic window")
            bits.pos = end
            self.history = list(history)
            return list(output)
        interval = Interval(bits)
        for i in range(active):
            key = (old[i+2]<<12) | (old[i+1]<<8) | (old[i]<<4)
            if i:
                key |= self.history[i-1]
            if i>=4 and sum(self.history[i-3:i])<5:
                key |= 65536
            pair = self.pair(interval,key)
            if pair is None:
                break
            self.history[i] = min(15,1+sum(pair))
            result[2*i:2*i+2] = pair
        interval.finish()
        for i,value in enumerate(result):
            if value and not bits.read(1):
                result[i] = -value
        return result

    def frame(self,bits,fields,side):
        # Caller consumes the optional TNS fields before the arithmetic reset.
        lengths,ends,active,_ = side
        windows = sum(lengths)
        pairs = 512//windows
        if fields['independent'] or bits.read(1):
            self.history = [0]*pairs
        elif not self.history:
            raise ValueError("missing initial spectral context")
        elif pairs!=len(self.history):
            old = self.history
            self.history = [old[i*len(old)//pairs] for i in range(pairs)]
        used = ends[active-1]//2 if active else 0
        result = []
        for _ in range(windows):
            result.extend(self.window(bits,pairs,used))
        return result
