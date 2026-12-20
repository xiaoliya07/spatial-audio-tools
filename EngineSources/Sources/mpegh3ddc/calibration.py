"""Align virtual speaker feeds at a single measured listening position."""
import json
import numpy as np


def vector(data, key, count, low, high):
    values = data.get(key, [0]*count)
    if (not isinstance(values,list) or len(values)!=count or
            any(type(v) not in (int,float) or not low<=v<=high for v in values)):
        raise ValueError(f'{key} requires {count} numbers in [{low}, {high}]')
    return np.array(values,dtype=float)


class Calibration:
    def __init__(self, path, count, hz):
        data = json.loads(path.read_text())
        if not isinstance(data,dict) or data.keys()-{'distance_m','latency_ms','trim_db'}:
            raise ValueError('expected distance_m and optional latency_ms, trim_db')
        distance = vector(data,'distance_m',count,.01,100)
        latency = vector(data,'latency_ms',count,0,500)
        trims = vector(data,'trim_db',count,-120,24)
        arrival = hz*(distance/343 + latency/1000)
        delay = np.round(arrival.max()-arrival,10)
        scale = (distance/distance.max())*10**(trims/20)
        # Give all outputs identical filter latency, even the undelayed channel.
        radius = 16 if np.any(delay!=np.floor(delay)) else 0
        ticks = np.arange(-radius,radius+1)
        taper = np.kaiser(len(ticks),8)
        self.offset = np.floor(delay).astype(int)
        self.filters = []
        for fraction,level in zip(delay-self.offset,scale):
            taps = np.sinc(ticks-fraction)*taper if fraction else (ticks==0).astype(float)
            self.filters.append(taps*(level/taps.sum()))
        self.tail = np.zeros((int(self.offset.max())+2*radius,count))
        self.report = dict(distance_m=distance.tolist(),latency_ms=latency.tolist(),
                           trim_db=trims.tolist(),gain_linear=scale.tolist(),
                           delay_samples=delay.tolist(),common_latency_samples=radius)

    def push(self, block):
        n = len(block)
        result = np.zeros((n+len(self.tail),block.shape[1]))
        result[:len(self.tail)] = self.tail
        for i,(start,taps) in enumerate(zip(self.offset,self.filters)):
            filtered = np.convolve(block[:,i],taps)
            result[start:start+len(filtered),i] += filtered
        self.tail = result[n:].copy()
        return result[:n]
