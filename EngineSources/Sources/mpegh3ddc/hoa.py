"""Single-layer ambient HOA transport and real ACN/N3D synthesis."""
from math import factorial, sqrt


def config(bits):
    read = bits.read
    order = bits.escaped(3,5)
    if order>6:
        raise ValueError('HOA order above six')
    info = dict(order=order,screen_relative=bool(read(1)),nfc=bool(read(1)))
    if info['nfc']:
        info['nfc_bits'] = read(32)
    minimum = bits.escaped(3,5)-1
    if minimum>order:
        raise ValueError('invalid HOA ambient order')
    info.update(minimum=minimum,single_layer=bool(read(1)),interpolation=read(3),
                method=read(1),vector_length=read(2),max_gain=read(3),frame_indicator=read(2))
    if minimum<order:
        info['transmitted_order'] = minimum+read((order-minimum).bit_length())
    n = (order+1)**2
    info.update(vq_bits=read((n.bit_length()-1).bit_length()),
                phase_shift=bool(minimum==1 and read(1)),predictors=read(2)+1,
                scale_bits=read(4)+1,prediction_bands=read(2),parametric_bands=read(2))
    return info


def profile(cfg):
    groups = [g for g in cfg.get('signal_groups',[]) if g['kind']=='hoa']
    elements = [e for e in cfg.get('elements',[]) if e.get('extension')==7]
    if not groups and not elements:
        return None
    if len(groups)!=1 or len(elements)!=1 or 'hoa' not in elements[0]:
        raise ValueError('expected one HOA group and configuration')
    info = elements[0]['hoa']
    if (not (info['minimum']+1)**2<=info['transport']==groups[0]['count']
            or (info['minimum']<info['order'] and 'transmitted_order' not in info)
            or info.get('transmitted_order',0)>info['order']
            or not info['single_layer'] or info['vector_length']==3 or info['frame_indicator']==3
            or any(info[k] for k in ('nfc','screen_relative','phase_shift','prediction_bands','parametric_bands'))):
        raise ValueError('requires single-layer ambient HOA without additional tools')
    return info


def frame(bits,info,history=None):
    count = (info['order']+1)**2
    ambient = (info['minimum']+1)**2
    bias = (3*count//2-1).bit_length()
    width = (bias+info['max_gain']).bit_length()
    reset = bool(bits.read(1))
    controls = []
    directions = []
    additional = info['transport']-ambient
    if additional<0:
        raise ValueError('missing HOA ambient channels')
    available = (info.get('transmitted_order',info['order'])+1)**2-ambient
    assignments = {}
    for i in range(info['transport']):
        if i<additional:
            kind = bits.read(2)
            if kind==0:
                index = bits.read(10)
                if index>900:
                    raise ValueError('invalid HOA direction')
                directions.append(index)
            elif kind==2:
                directions.append(None)
                if available<=0:
                    raise ValueError('no available HOA coefficient')
                if reset:
                    state = bits.read(2)
                    if state==3:
                        raise ValueError('invalid HOA transition')
                else:
                    if not history or i not in history:
                        raise ValueError('missing HOA assignment history')
                    previous,index = history[i]
                    state = (1 if previous==2 else 2) if bits.read(1) else 0
                if reset or state==1:
                    index = ambient+bits.read((available-1).bit_length())
                if index>=ambient+available or any(j==index for _,j in assignments.values()):
                    raise ValueError('invalid or duplicate HOA coefficient')
                assignments[i] = state,index
            else:
                raise ValueError('unsupported HOA vector or inactive channel')
        initial = bits.read(width)-bias if reset else None
        zeros = 0
        while not bits.read(1):
            zeros += 1
            if zeros>64:
                raise ValueError('invalid HOA gain code')
        delta = -1 if zeros==1 else max(0,zeros-1)
        controls.append((initial,delta,bool(bits.read(1))))
    if any(d is not None for d in directions) and bits.read(1):
        raise ValueError('HOA spatial prediction unsupported')
    if len(bits.data)*8-bits.pos>7:
        raise ValueError('unexpected HOA frame data')
    if history is not None:
        history.clear()
        history.update(assignments)
    return dict(gains=controls,directions=directions,assignments=assignments)


def basis(order,azimuth,z):
    """Evaluate real spherical harmonics via derivatives of Legendre polynomials."""
    import numpy as np
    from numpy.polynomial import Legendre
    azimuth,z = np.broadcast_arrays(azimuth,z)
    horizontal = np.sqrt(np.maximum(0,1-z*z))
    columns = []
    for n in range(order+1):
        p = Legendre.basis(n)
        for m in range(-n,n+1):
            k = abs(m)
            norm = sqrt((2*n+1)*(2 if k else 1)*factorial(n-k)/factorial(n+k))
            trig = np.sin if m<0 else np.cos
            columns.append(norm*p.deriv(k)(z)*horizontal**k*trig(k*azimuth))
    return np.stack(columns,axis=-1)


class Ambient:
    def __init__(self,info):
        import numpy as np
        from arithmetic import MODEL_FILE
        path = MODEL_FILE.with_name('hoa.bin')
        if not path.exists() or path.stat().st_size!=5208:
            raise ValueError('missing HOA data, run script/build_mpegh.sh')
        rom = np.fromfile(path,dtype='=f4').astype(float)
        self.window = rom[-1024:]
        self.width = info['transport']
        self.modes = (info['order']+1)**2
        order = info['minimum']
        n = (order+1)**2
        offset = 2*sum(i*i for i in range(2,order+1))
        self.matrix = basis(order,*rom[offset:offset+2*n].reshape(2,n)) if order>0 else np.ones((n,n))
        self.extra = self.width-n
        self.previous = [0]*self.extra
        if self.extra:
            path = MODEL_FILE.with_name('hoa-directions.bin')
            if not path.exists() or path.stat().st_size!=7200:
                raise ValueError('missing HOA directions, run script/build_mpegh.sh')
            grid = np.fromfile(path,dtype='=f4').astype(float).reshape(2,900)
            self.steering = basis(info['order'],*grid)
            self.fade = np.sin(np.arange(1024)*np.pi/2048)**2
        self.state = None

    def decode(self,signals,controls):
        import numpy as np
        if not controls or signals.shape!=(1024,self.width) or len(controls['gains'])!=self.width:
            raise ValueError('missing or inconsistent HOA frame')
        directions = controls['directions']
        assignments = controls['assignments']
        controls = controls['gains']
        if controls[0][0] is not None:
            self.state = np.array([-c[0] for c in controls],dtype=int)
        if self.state is None:
            raise ValueError('missing independent HOA gain state')
        delta = np.array([c[1] for c in controls])
        jump = np.array([c[2] for c in controls])
        gain = np.where(jump,2.,self.window[:,None])**delta
        values = np.ldexp(signals.astype(float),self.state)*gain
        self.state += delta
        if np.any(abs(self.state)>120):
            raise ValueError('HOA gain out of range')
        result = np.zeros((1024,self.modes))
        base = values[:,self.extra:]@self.matrix
        result[:,:len(self.matrix)] = base
        for i,(old,new) in enumerate(zip(self.previous,directions)):
            if new is None:
                if old:
                    raise ValueError('unsupported HOA direction to ambient switch')
                continue
            if old and new and old!=new:
                a,b = self.steering[old-1],self.steering[new-1]
                result += values[:,i,None]*(a+self.fade[:,None]*(b-a))
            elif new or old:
                result += values[:,i,None]*self.steering[(new or old)-1]
        for i,(_,index) in assignments.items():
            result[:,index] += values[:,i]
        self.previous = directions
        return result


def speaker_matrix(order,speakers):
    import numpy as np
    active = [i for i,s in enumerate(speakers) if s is not None]
    if not active:
        raise ValueError('HOA requires full-range speakers')
    az,el = np.deg2rad([speakers[i] for i in active]).T
    modes = basis(order,az,np.sin(el))
    # Regularized least squares limits gain for near-coincident loudspeakers.
    u,s,vh = np.linalg.svd(modes,full_matrices=False)
    decoder = (vh.T*(s/(s*s+(.01*s[0])**2)))@u.T
    matrix = np.zeros((len(decoder),len(speakers)))
    matrix[:,active] = decoder/np.linalg.norm(decoder)
    return matrix
