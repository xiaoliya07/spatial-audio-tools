#!/usr/bin/env python3
"""Convert the simple, single-mesh FBHead GLB into an OBJ for SceneKit."""

import json
import struct
import sys
from pathlib import Path


def read_glb(path: Path):
    data = path.read_bytes()
    magic, version, length = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF" or version != 2 or length > len(data):
        raise ValueError("unsupported GLB header")
    offset = 12
    json_chunk = None
    binary_chunk = None
    while offset < length:
        chunk_length, chunk_type = struct.unpack_from("<II", data, offset)
        chunk = data[offset + 8:offset + 8 + chunk_length]
        offset += 8 + chunk_length
        if chunk_type == 0x4E4F534A:
            json_chunk = json.loads(chunk.rstrip(b" \0").decode("utf-8"))
        elif chunk_type == 0x004E4942:
            binary_chunk = chunk
    if json_chunk is None or binary_chunk is None:
        raise ValueError("GLB is missing JSON or binary data")
    return json_chunk, binary_chunk


def accessor_values(document, binary, accessor_index):
    accessor = document["accessors"][accessor_index]
    view = document["bufferViews"][accessor["bufferView"]]
    component_format, component_size = {
        5123: ("H", 2),
        5126: ("f", 4),
    }[accessor["componentType"]]
    component_count = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}[accessor["type"]]
    stride = view.get("byteStride", component_size * component_count)
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    values = []
    for index in range(accessor["count"]):
        item_start = start + index * stride
        values.append(struct.unpack_from(
            "<" + component_format * component_count,
            binary,
            item_start,
        ))
    return values


def convert(source: Path, destination: Path):
    document, binary = read_glb(source)
    primitive = document["meshes"][0]["primitives"][0]
    positions = accessor_values(document, binary, primitive["attributes"]["POSITION"])
    normals = accessor_values(document, binary, primitive["attributes"]["NORMAL"])
    texcoords = accessor_values(document, binary, primitive["attributes"]["TEXCOORD_0"])
    indices = accessor_values(document, binary, primitive["indices"])

    lines = ["# Converted from vhs .glb", "o FBHead"]
    lines.extend("v %.9f %.9f %.9f" % value for value in positions)
    lines.extend("vn %.9f %.9f %.9f" % value for value in normals)
    lines.extend("vt %.9f %.9f" % (value[0], 1 - value[1]) for value in texcoords)
    for start in range(0, len(indices), 3):
        triangle = [indices[start + offset][0] + 1 for offset in range(3)]
        lines.append("f " + " ".join(f"{index}/{index}/{index}" for index in triangle))
    destination.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: convert_glb_to_obj.py input.glb output.obj")
    convert(Path(sys.argv[1]), Path(sys.argv[2]))
