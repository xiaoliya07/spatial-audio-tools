"""Speaker directions in degrees, independent of PCM rendering."""
def pair(angle, height=0):
    return [[angle,height],[-angle,height]]


# MPEG-H loudspeaker geometry indices, distinct from layout indices.
# Values are azimuth/elevation in degrees. None denotes an LFE channel.
geometry = {
    2: [0,0], 3: None, 10: [180,0], 19: [0,35], 22: [180,35],
    25: [0,90], 26: None, 29: [0,-15], 36: None,
}
for first, az, el in (
    (0,30,0), (4,110,0), (6,22,0), (8,135,0), (13,90,0),
    (15,60,0), (17,30,35), (20,135,35), (23,90,35), (27,45,-15),
    (30,110,35), (32,45,35), (34,45,0), (37,60,0), (39,30,0),
    (41,150,0),
):
    geometry.update(zip((first,first+1),pair(az,el)))


def _layouts():
    # Keep transport order, including separate slots for the two subwoofers.
    stereo = pair(30)
    centre = [[0,0]]
    rear = [[180,0]]
    surround = pair(110)
    front = stereo + centre
    base = front + [None]
    five_one = base + surround
    seven_one = base + pair(135) + pair(90)
    high = pair(30,35)
    dome = high + [[0,35]] + pair(110,35) + [[0,90]]
    return {
        1: centre, 2: stereo, 3: front, 4: front + rear,
        5: front + surround, 6: five_one, 7: five_one + pair(60),
        9: stereo + rear, 10: stereo + surround,
        11: five_one + rear, 12: five_one + pair(135),
        13: (pair(60) + centre + [None] + pair(135) + stereo + rear + [None]
             + pair(90) + pair(45,35) + [[0,35],[0,90]] + pair(135,35)
             + pair(90,35) + [[180,35],[0,-15]] + pair(45,-15)),
        14: five_one + high,
        15: base + pair(135) + [None] + pair(90) + pair(45,35) + [[180,35]],
        16: five_one + high + pair(110,35),
        17: five_one + dome, 18: five_one + pair(150) + dome,
        19: seven_one + high + pair(135,35),
        20: seven_one + pair(45,35) + pair(135,35) + pair(60),
    }


layouts = _layouts()


def flexible(bits, count):
    fine = bits.read(1)
    step = 1 if fine else 5
    speakers = []
    while len(speakers)<count:
        if bits.read(1):
            index = bits.read(7)
            if index not in geometry:
                raise ValueError(f'unknown flexible speaker index {index}')
            lfe = geometry[index] is None
            az,el = geometry[index] or {3:(0,0),26:(45,-15),36:(-45,-15)}[index]
        else:
            elevation = bits.read(2)
            if elevation==3:
                el = step*bits.read(7 if fine else 5)
                if el>90:
                    raise ValueError('invalid flexible elevation')
                if el and bits.read(1):
                    el = -el
            else:
                el = (0,35,-15)[elevation]
            az = step*bits.read(8 if fine else 6)
            if az>180:
                raise ValueError('invalid flexible azimuth')
            if 0<az<180 and bits.read(1):
                az = -az
            lfe = bool(bits.read(1))
        speakers.append(dict(azimuth=az,elevation=el,lfe=lfe))
        if 0<abs(az)<180 and bits.read(1):
            if len(speakers)==count:
                raise ValueError('mirror exceeds flexible speaker count')
            speakers.append(dict(azimuth=-az,elevation=el,lfe=lfe))
    return dict(angle_step=step,flexible_speakers=speakers)
