"""Long-term postfilter for 1024-sample FD synthesis blocks."""
from functools import lru_cache
import numpy as np
from arithmetic import MODEL_FILE


@lru_cache(maxsize=1)
def kernels():
    path = MODEL_FILE.with_name('ltpf.bin')
    if not path.exists():
        raise ValueError('missing LTPF coefficients, run script/build_mpegh.sh')
    data = np.fromfile(path,dtype='=f4').astype(float)
    if data.size!=44 or not np.isfinite(data).all():
        raise ValueError('invalid LTPF coefficient file')
    return data[:16].reshape(2,8),data[16:].reshape(4,7)


def pitch(rate,index):
    minimum = 2*round(rate*34/25600)
    half = 2*(324-2*minimum)
    whole = minimum-4
    if index<half:
        return minimum+index//2,index%2
    if index<half+whole:
        return 324-minimum+index-half,0
    return 320+2*(index-half-whole),0


def continuation(past,residual):
    # Solve the order-24 autocorrelation system directly. The residual
    # represents the discrepancy between old and new feedback at the seam.
    corr = np.correlate(past,past,'full')[len(past)-1:len(past)+24]
    corr[0] = max(corr[0],100/32768**2)*1.0001
    indices = np.arange(24)
    predictor = np.linalg.solve(corr[abs(indices[:,None]-indices)],corr[1:])
    history = np.empty(152)
    history[:24] = residual
    for i in range(24,152):
        history[i] = history[i-24:i] @ predictor[::-1]
    history[-64:] *= np.arange(64,0,-1)/64
    return history[24:]


class Postfilter:
    def __init__(self,rate):
        self.rate = rate
        self.previous = None
        self.inputs = np.zeros(6)
        self.outputs = np.zeros(1024)

    def push(self,pcm,params):
        previous = self.previous
        self.previous = params
        if params is None and previous is None:
            self.inputs[:] = pcm[-6:]
            self.outputs[:] = pcm
            return pcm
        feedback,feedforward = kernels()
        x = np.concatenate((self.inputs,pcm))
        self.inputs[:] = pcm[-6:]
        y = np.concatenate((self.outputs,pcm))
        out = y[1024:]

        def apply(start,end,setting,ramp=None,change=False):
            if setting is None:
                return
            index,level = setting
            lag,phase = pitch(self.rate,index)
            gain = (level+1)/16
            def correction(a,b):
                past = 1024+a-lag-4
                predicted = np.correlate(y[past:past+b-a+7],feedback[phase],'valid')
                direct = np.convolve(x[a:b+6],feedforward[level],'valid')
                return gain*(predicted-.95*direct)

            if change:
                error = pcm[start-24:start]-out[start-24:start]+correction(start-24,start)
                out[start:end] -= continuation(out[start-256:start],error)
            # No output in this chunk can depend on another sample in it.
            for a in range(start,end,lag-3):
                b = min(end,a+lag-3)
                delta = correction(a,b)
                if ramp is not None:
                    delta *= ramp[a-start:b-start]
                out[a:b] += delta

        apply(0,512,previous)
        if params==previous:
            apply(512,1024,params)
        else:
            if previous is None or params is None:
                fade = np.arange(128)/128
                apply(512,640,previous or params,fade if previous is None else 1-fade)
            else:
                apply(512,640,params,change=True)
            apply(640,1024,params)
        self.outputs[:] = out
        return out
