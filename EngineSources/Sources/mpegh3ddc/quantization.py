"""Rebuild unfiltered frequency lines from signed spectral integers."""
import numpy as np

RECORD = np.dtype([('info','<i4',6), ('groups','<i2',8), ('ends','<i2',128),
                   ('scales','<i2',128), ('codes','<i4',1024)])


def records(path, frames, channels):
    if not path.is_file() or path.stat().st_size != RECORD.itemsize*frames*channels:
        raise ValueError("incomplete quantized spectra, rebuild the MPEG-H backend")
    return np.memmap(path, mode='r', dtype=RECORD).reshape(frames,channels)


def reconstruct(record, channel, short):
    index, windows, count, stride, active, noise = map(int,record['info'])
    if index != channel or windows != (8 if short else 1):
        raise ValueError("quantized channel or window mismatch")
    if not 1<=count<=windows or not 0<=active<=stride<=128//windows:
        raise ValueError("invalid scale factor dimensions")
    if noise:
        raise ValueError("quantized synthesis does not support noise filling")
    sizes = record['groups'][:count].astype(int)
    if np.any(sizes<=0) or sizes.sum()!=windows:
        raise ValueError("invalid short-window grouping")
    result = np.zeros((windows,1024//windows),dtype=np.float32)
    if not active:
        return result.ravel()
    ends = record['ends'][:active].astype(int)
    widths = np.diff(ends,prepend=0)
    if np.any(widths<=0) or ends[-1]>result.shape[1]:
        raise ValueError("invalid scale factor boundaries")
    # Each group shares the factors signalled for its first window.
    first = np.cumsum(sizes)-sizes
    factors = record['scales'][:windows*stride].reshape(windows,stride)[first,:active]
    if np.any((factors<0)|(factors>255)):
        raise ValueError("invalid scale factor")
    gain = np.exp2((factors.astype(float)-100)/4).astype(np.float32)
    weights = np.repeat(np.repeat(gain,sizes,axis=0),widths,axis=1)
    q = record['codes'].reshape(result.shape)[:,:ends[-1]].astype(float)
    amplitude = np.minimum(np.abs(q),8191)**(4/3)
    result[:,:ends[-1]] = np.copysign(amplitude,q).astype(np.float32)*weights
    return result.ravel()


def descriptor(codes, side):
    lengths,ends,active,values = side
    stride = len(ends)
    row = np.zeros((),dtype=RECORD)
    row['info'] = [0,sum(lengths),len(lengths),stride,active,0]
    row['groups'][:len(lengths)] = lengths
    row['ends'][:active] = ends[:active]
    row['codes'] = codes
    window = 0
    for group,length in enumerate(lengths):
        region = slice(window*stride,window*stride+active)
        row['scales'][region] = values[group*active:(group+1)*active]
        window += length
    return row


def with_direct_scales(capture, side, frame):
    """Verify the decoded side information without using the reference gains."""
    row = descriptor(capture['codes'],side)
    for field in ('info','groups','ends'):
        if not np.array_equal(row[field],capture[field]):
            raise ValueError(f"scale factor {field} mismatch in frame {frame}")
    lengths,ends,active,_ = side
    window = 0
    for group,length in enumerate(lengths):
        start = window*len(ends)
        region = slice(start,start+active)
        if not np.array_equal(row['scales'][region],capture['scales'][region]):
            raise ValueError(f"scale factor mismatch in frame {frame}, group {group}")
        window += length
    return row


class NoiseFill:
    """One deterministic noise sequence per discrete channel."""

    def __init__(self):
        self.seed = 12345

    def sign(self):
        self.seed = (69069*self.seed+5) & 0xffffffff
        return -1 if self.seed & 65536 else 1

    @staticmethod
    def stereo_band(noise, history):
        # Work in the unscaled domain, matching energy over the whole group.
        mixed = 4.0*noise
        deficit = mixed.size - np.sum(mixed*mixed)
        if deficit>0:
            power = np.sum(history*history,dtype=float)
            if power>0:
                mixed += history*min(10.,np.sqrt(deficit/power))
            energy = np.sum(mixed*mixed)
            if energy>0:
                mixed *= min(10.,np.sqrt(mixed.size/(energy+1e-8)))
        return mixed

    def apply(self, lines, side, parameter, sequence, previous=None, limit=None, tiles=None):
        if previous is not None or (sequence in (1,4) and 0 < parameter < 32):
            parameter <<= 3
        level, bias = divmod(parameter,32)
        base = 2**((level-14)/3) if level else 0.
        lengths, ends, active, values = side
        windows = lines.reshape(sum(lengths),-1)
        if previous is not None:
            previous = previous.reshape(windows.shape)
        threshold = 20 if sequence==2 else 160
        cursor = 0
        for group,length in enumerate(lengths):
            for band in range(active if limit is None else min(active,limit)):
                start = ends[band-1] if band else 0
                if start < threshold:
                    continue
                block = windows[cursor:cursor+length,start:ends[band]]
                missing = block==0
                n = np.count_nonzero(missing)
                if not n:
                    continue
                # Entirely empty bands get a gain adjustment shared across
                # all windows in the group. Isolated holes keep the band gain.
                scale = values[group*active+band]
                if n==block.size:
                    scale += bias-16
                if tiles is None:
                    noise = np.fromiter((self.sign() for _ in range(n)),np.int8,n)*base
                else:
                    # Each window consumes the main signs, then independent
                    # signs in bin-major order for each tile source.
                    dest = tiles.reshape(len(tiles),*windows.shape)
                    for w,mask in enumerate(missing):
                        holes = int(mask.sum())
                        if not holes:
                            continue
                        total = holes*(1+len(tiles))
                        signs = np.fromiter((self.sign() for _ in range(total)),np.int8,total)
                        samples = signs*(base*2**((scale-100)/4))
                        block[w,mask] = samples[:holes]
                        dest[:,cursor+w,start:ends[band]][:,mask] = samples[holes:].reshape(holes,-1).T
                    continue
                if previous is not None and n==block.size:
                    history = previous[cursor:cursor+length,start:ends[band]]
                    noise = self.stereo_band(noise,history.ravel())
                block[missing] = noise*2**((scale-100)/4)
            cursor += length
