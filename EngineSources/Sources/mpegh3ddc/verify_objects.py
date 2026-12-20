"""Compare two complete object captures on the core sample clock."""
import argparse
import json
from pathlib import Path
import wave

import numpy as np


def compare(native, reference):
    a,b = [json.loads((p/'report.json').read_text()) for p in (native,reference)]
    for key in ('object_samples','object_hz','objects'):
        if a[key]!=b[key]:
            raise ValueError(f'inconsistent {key}')
    count = a['objects']
    size = a['object_samples']
    if count<1 or size<1:
        raise ValueError('empty capture')
    x,y = [np.memmap(p/'objects.f32',mode='r',dtype='<f4').reshape(size,count)
           for p in (native,reference)]
    power,error,peak,delta = np.zeros((4,count))
    for first in range(0,size,16384):
        end = first+16384
        block = y[first:end].astype(float)
        diff = x[first:end]-block
        if not np.isfinite(diff).all():
            raise ValueError('invalid PCM')
        power += np.sum(block**2,axis=0)
        error += np.sum(diff**2,axis=0)
        np.maximum(peak,np.max(abs(block),axis=0),out=peak)
        np.maximum(delta,np.max(abs(diff),axis=0),out=delta)
    events = [np.loadtxt(p/'timeline.csv',delimiter=',',skiprows=2,ndmin=2)
              for p in (native,reference)]
    if events[0].shape!=events[1].shape or not np.array_equal(events[0][:,:2],events[1][:,:2]):
        raise ValueError('object event clocks differ')
    offsets = abs(events[0]-events[1]).max(axis=0)
    rows = []
    for i in range(count):
        with wave.open(str(native/f'object-{i+1:03}.wav')) as w:
            if w.getparams()[:4]!=(1,3,a['object_hz'],size):
                raise ValueError(f'invalid stem {i+1}')
        snr = 10*np.log10(power[i]/error[i]) if power[i] and error[i] else None
        rows.append(dict(object=i+1,reference_peak=peak[i],max_error=delta[i],snr_db=snr))
    return dict(samples=size,events=len(events[0]),metadata_max_errors=offsets.tolist(),
                max_error=delta.max(),objects=rows)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('native',type=Path)
    parser.add_argument('reference',type=Path)
    args = parser.parse_args()
    print(json.dumps(compare(args.native,args.reference),indent=2,allow_nan=False))
