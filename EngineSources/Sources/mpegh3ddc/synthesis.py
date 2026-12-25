"""Floating point IMDCT synthesis for 1024/128 frequency-domain frames."""
from functools import lru_cache
import numpy as np


@lru_cache(maxsize=2)
def phases(n):
    # Shift a 2N-point Fourier series by (N+1)/2 and modulate by half a bin.
    shift = (n+1)/2
    return (np.exp(1j*np.pi*shift*np.arange(n)/n),
            np.exp(1j*np.pi*(np.arange(2*n)+shift)/(2*n)))


def imdct(spectrum,kernel=0):
    n = spectrum.shape[-1]
    before,after = phases(n)
    if kernel not in (0,1,2,3):
        raise ValueError("invalid transform kernel")
    # Mixed symmetry uses integer bins. Reversing k to N-1-k and
    # alternating the samples maps cosine k to sine k+1.
    if kernel in (1,2):
        x = spectrum[...,::-1] if kernel==1 else spectrum
        y = np.fft.ifft(x*before,n=2*n,axis=-1).real*2
        if kernel==1:
            y[...,1::2] *= -1
        return y
    y = np.fft.ifft(spectrum*before,n=2*n,axis=-1)*after
    return (y.imag if kernel==3 else y.real)*2


@lru_cache(maxsize=4)
def slope(n, shape):
    if shape == 0:
        return np.sin(np.pi*(np.arange(n)+.5)/(2*n))
    if shape == 1:
        weights = np.kaiser(n+1,np.pi*(4 if n==1024 else 6))
        return np.sqrt(np.cumsum(weights[:-1])/weights.sum())
    raise ValueError("unknown window shape")


def transition(shape):
    return np.concatenate((np.zeros(448),slope(128,shape),np.ones(448)))


class Synthesis:
    def __init__(self):
        self.tail = np.zeros(1024)

    def push(self, spectrum, sequence, previous, current, kernel=0):
        if spectrum.shape!=(1024,) or not np.isfinite(spectrum).all():
            raise ValueError("invalid spectrum")
        if sequence == 2:
            # The first short block crosses the frame boundary. Subsequent
            # blocks share the current symmetry on both sides.
            blocks = spectrum.reshape(8,128)
            windows = imdct(blocks,3*(kernel&1))
            if kernel in (1,2):
                windows[0] = imdct(blocks[0],kernel)
            frame = np.zeros(2048)
            for i,w in enumerate(windows):
                start = 448 + i*128
                frame[start:start+128] += w[:128]*slope(128,current if i else previous)
                frame[start+128:start+256] += w[128:]*slope(128,current)[::-1]
        elif sequence in (0,1,3,4):
            frame = imdct(spectrum,kernel)
            left = transition(previous) if sequence in (3,4) else slope(1024,previous)
            right = transition(current) if sequence in (1,4) else slope(1024,current)
            frame[:1024] *= left
            frame[1024:] *= right[::-1]
        else:
            raise ValueError("unknown window sequence")
        result = frame[:1024]+self.tail
        self.tail = frame[1024:]
        return result


def synthesize(folder, cfg, frames, dequantize=False, source=None):
    """Synthesize captured pre-IMDCT spectra and validate the core PCM clock."""
    from contextlib import ExitStack
    groups = cfg.get('signal_groups',[])
    if not groups or any(g['kind'] not in ('channels','objects') for g in groups):
        raise ValueError("synthesis requires discrete channels or objects")
    channels = cfg['transport_signals']
    objects = cfg['declared_objects']
    bed = channels-objects
    path = folder/'spectra.bin'
    record = np.dtype([('info','<i4',8),('lines','<f4',1024)])
    if not path.exists() or path.stat().st_size!=frames*channels*record.itemsize:
        raise ValueError("incomplete spectrum capture, require FD frames and rebuilt backend")
    spectra = np.memmap(path,dtype=record,mode='r').reshape(frames,channels)
    comparison = {}
    if dequantize:
        from quantization import records, reconstruct, with_direct_scales
        from scalefactors import supported, scale_frames
        integers = records(folder/'quantized.bin',frames,channels)
        comparison = dict(inverse_quantization=True, spectral_peak_relative_error=0.,
                          spectral_values=frames*channels*1024)
    banks = [Synthesis() for _ in range(channels)]
    peak = energy = error = 0.
    with ExitStack() as stack:
        if dequantize:
            direct = source is not None and supported(cfg)
            comparison["scale_source"] = "bitstream" if direct else "backend"
            if direct:
                sides = scale_frames(source,cfg)
                stack.callback(sides.close)
                comparison["scale_values"] = 0
        streams = []
        for name,first,width in [('bed.pcm',0,bed),('objects.f32',bed,objects)]:
            if not width:
                continue
            source = folder/name
            reference = stack.enter_context(source.open('rb'))
            out = stack.enter_context((folder/(name+'.new')).open('xb'))
            if first==0 and bed:
                header = reference.readline(64)
                if not header.startswith(b'BED1,') or not header.endswith(b'\n'):
                    raise ValueError("missing bed sample clock")
                out.write(header)
            if source.stat().st_size-reference.tell()!=frames*1024*width*4:
                raise ValueError("core PCM length mismatch")
            streams.append((source,reference,out,slice(first,first+width)))
        for number,group in enumerate(spectra):
            block = np.empty((1024,channels),dtype='<f4')
            for expected,row in enumerate(group):
                index,n,sequence,previous,current,alias_in,alias_out,fac = row['info']
                if index!=expected or n!=1024 or alias_in not in (0,1) or alias_out not in (0,1) or fac:
                    raise ValueError("unsupported channel order, transform kernel or FAC")
                lines = row['lines']
                if dequantize:
                    quantized = integers[number,expected]
                    if direct:
                        side = next(sides,None)
                        if side is None:
                            raise ValueError("missing scale factor frame")
                        quantized = with_direct_scales(quantized,side,number)
                        comparison["scale_values"] += len(side[3])
                    rebuilt = reconstruct(quantized,expected,sequence==2)
                    # A zero reference must remain zero. Check every bin so that
                    # omitted spectral tools cannot hide behind a loud peak.
                    error_bins = np.abs(rebuilt.astype(float)-lines)
                    relative = np.max(error_bins/np.maximum(np.abs(lines.astype(float)),1e-30))
                    if not np.isfinite(relative) or relative > 1e-6:
                        raise ValueError(f"unmatched spectral processing at frame {number}, channel {index}")
                    comparison['spectral_peak_relative_error'] = max(
                        comparison['spectral_peak_relative_error'],float(relative))
                    lines = rebuilt
                block[:,index] = banks[index].push(lines,sequence,previous,current,2*int(alias_in)+int(alias_out))/32768
            for _,reference,out,span in streams:
                pcm = block[:,span]
                expected = np.frombuffer(reference.read(pcm.nbytes),dtype='<f4').reshape(pcm.shape)
                delta = pcm.astype(float)-expected
                if not np.isfinite(delta).all():
                    raise ValueError("nonfinite synthesis result")
                peak = max(peak,float(np.max(np.abs(delta))))
                energy += float(np.sum(expected.astype(float)**2))
                error += float(np.sum(delta**2))
                out.write(pcm.tobytes())
        if dequantize and direct and next(sides,None) is not None:
            raise ValueError("extra scale factor frame")
    # Do not silently drop postfiltering or other tools missing from this path.
    if peak > 1e-4:
        raise ValueError(f"unsupported synthesis mismatch, peak error {peak:g}")
    for source,_,out,_ in streams:
        source.with_name(source.name+'.new').replace(source)
    del spectra
    path.unlink()
    if dequantize:
        del integers
        (folder/'quantized.bin').unlink()
    return dict(**comparison,method='imdct',frames=frames,channels=channels,peak_error=peak,
                rms_error=(error/(frames*channels*1024))**.5,
                snr_db=float(10*np.log10(energy/error)) if error and energy else None)
