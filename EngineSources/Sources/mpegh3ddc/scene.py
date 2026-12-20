"""MHAS AudioSceneInfo. Quantized interaction fields retain wire values."""


def group(read):
    result = dict(id=read(7), switchable=bool(read(1)), default_on=bool(read(1)))
    if read(1):
        result["position_codes"] = {
            axis: [read(width), read(width)]
            for axis, width in (("azimuth", 7), ("elevation", 5), ("distance", 4))
        }
    if read(1):
        result["gain_codes"] = [read(6), read(5)]
    count = read(7) + 1
    if read(1):
        first = read(7)
        if first + count > 128:
            raise ValueError("MAE element ID overflow")
        result["element_ids"] = list(range(first, first + count))
    else:
        result["element_ids"] = [read(7) for _ in range(count)]
    return result


def switch(read):
    result = dict(id=read(5), switchable=bool(read(1)))
    if result["switchable"]:
        result["default_on"] = bool(read(1))
    result["group_ids"] = [read(7) for _ in range(read(5) + 1)]
    result["default_group"] = read(7)
    return result


def condition(read):
    result = dict(reference_id=read(7), on=bool(read(1)))
    if result["on"]:
        result["lock_gain"] = bool(read(1))
        if read(1):
            result["gain_code"] = read(8)
        result["lock_position"] = bool(read(1))
        if read(1):
            result["position_codes"] = [read(8), read(6), read(4)]
    return result


def preset(read):
    return dict(id=read(5), kind=read(5),
                conditions=[condition(read) for _ in range(read(4) + 1)])


def dataset(kind, read):
    def string(size):
        return read(size * 8).to_bytes(size, "big").decode("utf-8", errors="replace")

    if kind == 2:
        return [dict(group_id=read(7), content_kind=read(4),
                     language=string(3) if read(1) else None)
                for _ in range(read(7) + 1)]
    if kind in (0, 1, 5):
        return [dict(id=read(7 if kind == 0 else 5),
                     names=[dict(language=string(3), text=string(read(8) + 1))
                            for _ in range(read(4) + 1)])
                for _ in range(read(7) + 1)]
    return None


def scene(bits):
    read = bits.read
    if not read(1):
        return dict(main=False, id_offset=read(7) + 1, max_id=read(7))
    result = dict(main=True, scene_id=read(8) if read(1) else None)
    for name, width, parse in (("groups", 7, group), ("switch_groups", 5, switch),
                               ("presets", 5, preset)):
        records = [parse(read) for _ in range(read(width))]
        if len({item["id"] for item in records}) != len(records):
            raise ValueError(f"duplicate MAE ID in {name}")
        result[name] = records
    result["datasets"] = []
    for _ in range(read(4)):
        kind, size = read(4), read(16)
        # A data set may start between octets. Bound its reader independently
        # so a corrupt string length cannot consume the following record.
        payload = read(size * 8).to_bytes(size, "big")
        decoded = dataset(kind, type(bits)(payload).read)
        result["datasets"].append(dict(type=kind, size=size, records=decoded))
    result["max_id"] = read(7)
    return result
