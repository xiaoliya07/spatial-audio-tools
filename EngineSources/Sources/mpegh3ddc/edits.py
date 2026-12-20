"""Translate MP4 track edits into sample-accurate playback spans."""
from struct import iter_unpack, unpack_from


def read_edits(data, movie, track, media, tables, boxes):
    def child(parent, name):
        matches = [(a,b) for tag,a,b in boxes(data,*parent) if tag==name]
        if len(matches)>1:
            raise ValueError('duplicate '+name.decode())
        return matches[0] if matches else None

    def version(span):
        if not span or span[1]-span[0]<8 or data[span[0]] not in (0,1):
            raise ValueError('missing or invalid MP4 timing box')
        return data[span[0]]

    def scale(parent,name):
        span = child(parent,name)
        offset = 20 if version(span) else 12
        if span[1]-span[0]<offset+4:
            raise ValueError('short '+name.decode())
        hz, = unpack_from('>I',data,span[0]+offset)
        if not hz:
            raise ValueError('zero MP4 timescale')
        return hz

    container = child(track,b'edts')
    span = child(container,b'elst') if container else None
    if not span:
        return None
    wide = version(span)
    a,b = span
    count, = unpack_from('>I',data,a+4)
    if count>65536 or b-a!=8+count*(20 if wide else 12):
        raise ValueError('invalid elst size')
    entries = [dict(duration=d,media_time=t,rate_fixed=r)
               for d,t,r in iter_unpack('>Qqi' if wide else '>Iii',data[a+8:b])]
    if not entries:
        return None
    timing = dict(movie_scale=scale(movie,b'mvhd'),media_scale=scale(media,b'mdhd'),
                  edits=entries,composition_offsets=b'ctts' in tables)
    if b'stts' in tables:
        a,b = tables[b'stts']
        if b-a<8 or b-a!=8+8*unpack_from('>I',data,a+4)[0]:
            raise ValueError('invalid stts size')
        timing['runs'] = list(iter_unpack('>II',data[a+8:b]))
    return timing


def plan(timing,rate,frames):
    if not timing:
        return None
    if rate<=0:
        raise ValueError('unknown core sample rate')
    movie,media = timing['movie_scale'],timing['media_scale']
    runs = timing.get('runs',[])
    if timing['composition_offsets'] or sum(n for n,_ in runs)!=frames:
        raise ValueError('edit list requires a complete unshifted frame clock')
    for i,(n,delta) in enumerate(runs):
        if not n or not delta or delta*rate!=1024*media:
            if i!=len(runs)-1 or n!=1 or not 0<delta*rate<1024*media:
                raise ValueError('unsupported MP4 sample timing')
    ticks = cursor = 0
    spans = []
    for edit in timing['edits']:
        start = edit['media_time']
        if edit['rate_fixed']!=65536 or start < -1 or not edit['duration']:
            raise ValueError('unsupported MP4 edit rate, start or duration')
        ticks += edit['duration']
        # Round cumulative boundaries so fractional ticks cannot drift.
        end = (ticks*rate+movie//2)//movie
        length = end-cursor
        source = None if start==-1 else (start*rate+media//2)//media
        if source is not None and source+length>frames*1024:
            raise ValueError('edit outside decoded audio')
        if length:
            spans.append(dict(output=cursor,source=source,length=length))
        cursor = end
    if not cursor or cursor>0xffffffff//3:
        raise ValueError('invalid edited WAV length')
    return spans


def blocks(samples,spans):
    import numpy as np
    for span in spans:
        start = span['source']
        for offset in range(0,span['length'],8192):
            n = min(8192,span['length']-offset)
            if start is None:
                yield np.zeros((n,samples.shape[1]),dtype=samples.dtype)
            else:
                block = samples[start+offset:start+offset+n]
                if len(block)!=n:
                    raise ValueError('short edit source')
                yield block


class Playback:
    """Spool rendered frames for repeated and out-of-order media ranges."""
    def __init__(self,stack,folder,width,spans,consumer):
        from tempfile import TemporaryFile
        self.cursor = 0
        self.direct = len(spans)==1 and spans[0]['source'] is not None
        self.file = None if self.direct else stack.enter_context(TemporaryFile(dir=folder))
        self.width = width
        self.spans = spans
        self.consumer = consumer

    def push(self,values):
        import numpy as np
        if not np.isfinite(values).all():
            raise ValueError('nonfinite edit source')
        if self.direct:
            start = self.spans[0]['source']-self.cursor
            stop = start+self.spans[0]['length']
            if stop>0 and start<len(values):
                self.consumer(values[max(0,start):stop])
            self.cursor += len(values)
        else:
            self.file.write(np.asarray(values,dtype='<f8').tobytes())

    def finish(self):
        import numpy as np
        if self.direct:
            if self.cursor<self.spans[0]['source']+self.spans[0]['length']:
                raise ValueError('short edit source')
            return
        self.file.flush()
        data = np.memmap(self.file,dtype='<f8',mode='r').reshape(-1,self.width)
        for block in blocks(data,self.spans):
            self.consumer(block)
