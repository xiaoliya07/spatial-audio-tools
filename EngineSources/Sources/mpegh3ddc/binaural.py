"""Virtual loudspeakers with measured ear responses and streaming overlap-add."""
from math import gcd
import numpy as np
from objects import direction


def sofa_filters(path, speakers, hz):
    import h5py
    with h5py.File(path,'r') as f:
        if f.attrs.get('SOFAConventions') != b'SimpleFreeFieldHRIR':
            raise ValueError('expected SimpleFreeFieldHRIR')
        pos = f['SourcePosition']
        if pos.attrs.get('Type')!=b'spherical' or not pos.attrs.get('Units',b'').startswith(b'degree'):
            raise ValueError('expected spherical SOFA coordinates in degrees')
        if not (np.allclose(f['ListenerView'][:],[1,0,0]) and
                np.allclose(f['ListenerUp'][:],[0,0,1])):
            raise ValueError('unsupported listener orientation')
        receivers = f['ReceiverPosition']
        if (receivers.shape!=(2,3,1) or receivers.attrs.get('Type')!=b'cartesian'
                or not receivers[0,1,0]>0>receivers[1,1,0]):
            raise ValueError('expected left then right ear')
        rate, = f['Data.SamplingRate'][:]
        if not 8000<=rate<=192000 or rate!=int(rate):
            raise ValueError('invalid SOFA sample rate')
        rate = int(rate)
        ir = f['Data.IR']
        if (ir.ndim!=3 or ir.shape[1]!=2 or not 1<=ir.shape[2]<=65536
                or pos.shape!=(ir.shape[0],3) or not 1<=len(pos)<=100000):
            raise ValueError('invalid SOFA response grid')
        coords = pos[:]
        if not np.isfinite(coords).all() or not np.allclose(coords[:,2],coords[0,2]):
            raise ValueError('expected one finite SOFA measurement radius')
        axes = np.array([direction(a,e) for a,e,_ in coords])
        # Map LFE to a virtual frontal source. No additional bass management.
        indices = [int(np.argmax(axes @ direction(*(s or (0,0))))) for s in speakers]
        delays = np.broadcast_to(f['Data.Delay'][:],(len(pos),2))[indices]
        if not (np.all(delays>=0) and np.all(delays<=rate) and np.all(delays==np.rint(delays))):
            raise ValueError('expected nonnegative integer SOFA delays up to one second')
        bank = np.zeros((ir.shape[2]+int(delays.max()),len(speakers),2))
        for channel,index in enumerate(indices):
            for ear,offset in enumerate(delays[channel].astype(int)):
                bank[offset:offset+ir.shape[2],channel,ear] = ir[index,ear]
    if not np.isfinite(bank).all():
        raise ValueError('nonfinite SOFA response')
    if rate!=hz:
        from scipy.signal import resample_poly
        divisor = gcd(rate,hz)
        bank = resample_poly(bank,hz//divisor,rate//divisor,axis=0)*(rate/hz)
    return bank,dict(sofa=str(path),measurement_hz=rate,measurement_indices=indices,
                     measurement_angles=coords[indices,:2].tolist(),filter_samples=len(bank))


class Ears:
    def __init__(self, bank):
        self.bank = bank
        self.tail = np.zeros((len(bank)-1,2))
        self.size = 0

    def push(self, block):
        length = len(block)+len(self.tail)
        size = 1 << (length-1).bit_length()
        if size!=self.size:
            self.filters = np.fft.rfft(self.bank,n=size,axis=0)
            self.size = size
        signals = np.fft.rfft(block,n=size,axis=0)
        stereo = np.einsum('fc,fce->fe',signals,self.filters)
        result = np.fft.irfft(stereo,n=size,axis=0)[:length]
        result[:len(self.tail)] += self.tail
        self.tail = result[len(block):].copy()
        return result[:len(block)]


def brir_filters(folder, speakers, hz):
    """One measured stereo room impulse per virtual speaker, in output order."""
    import wave
    pairs = []
    for index in range(len(speakers)):
        path = folder/f'speaker-{index+1:03}.wav'
        with wave.open(str(path),'rb') as stream:
            n = stream.getnframes()
            width = stream.getsampwidth()
            if (stream.getframerate()!=hz or stream.getnchannels()!=2 or
                    width not in (2,3,4) or not 1<=n<=2*hz):
                raise ValueError(f'invalid stereo room impulse: {path}')
            raw = stream.readframes(n)
        if len(raw)!=n*2*width:
            raise ValueError(f'truncated impulse: {path}')
        if width==3:
            # Insert a zero least significant byte, retaining the sign bit.
            padded = np.zeros((n*2,4),dtype='u1')
            padded[:,1:] = np.frombuffer(raw,'u1').reshape(-1,3)
            raw,width = padded,4
        pairs.append(np.frombuffer(raw,f'<i{width}').reshape(-1,2)/(2**(8*width-1)))
    bank = np.zeros((max(map(len,pairs)),len(pairs),2))
    for index,pair in enumerate(pairs):
        bank[:len(pair),index] = pair
    return bank,dict(brir=str(folder),filter_samples=len(bank))
