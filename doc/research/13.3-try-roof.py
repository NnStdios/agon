#!/usr/bin/env python3
"""Puts a shed over the spawn of the built copy of the test map, to look at snow (TODO 13.3) staying out of it
without touching the map. It has a roof and two walls, and is open ahead of the spawn and to its left.

  zig build --fork=../ousia -Doptimize=ReleaseFast
  python3 doc/research/13.3-try-roof.py
  zig-out/bin/client

Only zig-out changes; `python3 doc/research/13.3-try-roof.py none` takes the shed away again.
`--install FOLDER` before that is for a build with another prefix than zig-out.
"""
import glob, json, os, shutil, struct, subprocess, sys, tempfile

root = os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "../.."))
args = sys.argv[1:]
install = os.path.join(root, "zig-out")
if args[:1] == ["--install"]:
    install, args = os.path.realpath(args[1]), args[2:]

converters = glob.glob(f"{root}/.zig-cache/o/*/assetc_map")
if not converters or not os.path.isdir(f"{install}/data/maps"):
    sys.exit("build Agon first: zig build --fork=../ousia -Doptimize=ReleaseFast")

# Middle and size of each box, metres, in the GLB's axes.
boxes = [] if args == ["none"] else [
    ((-3, 3.1, -12), (8, 0.2, 6)),
    ((-3, 1.5, -14.9), (8, 3, 0.2)),
    ((-6.9, 1.5, -12), (0.2, 3, 6)),
]

glb = open(f"{root}/maps/test_level.glb", "rb").read()
length = struct.unpack("<I", glb[12:16])[0]
scene = json.loads(glb[20:20 + length])
data = bytearray(glb[28 + length:][:struct.unpack("<I", glb[20 + length:24 + length])[0]])


def accessor(layout, rows, kind, **limits):
    """Appends `rows` to the file's data and returns their accessor's index."""
    data.extend(b"\0" * (-len(data) % 4))
    packed = b"".join(struct.pack(layout, *row) for row in rows)
    scene["bufferViews"].append({"buffer": 0, "byteOffset": len(data), "byteLength": len(packed)})
    data.extend(packed)
    scene["accessors"].append({"bufferView": len(scene["bufferViews"]) - 1, "componentType": 5126 if "f" in layout else 5123, "count": len(rows), "type": kind, **limits})
    return len(scene["accessors"]) - 1


for middle, size in boxes:
    corners, normals, indices = [], [], []
    for axis in range(3):
        for side in (-0.5, 0.5):
            first = len(corners)
            for across, along in ((-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)):
                corner, normal = [0, 0, 0], [0, 0, 0]
                corner[axis], corner[(axis + 1) % 3], corner[(axis + 2) % 3] = side, across, along
                normal[axis] = 2 * side
                corners.append([c * s for c, s in zip(corner, size)])
                normals.append(normal)
            indices += [[first + i] for i in ((0, 1, 2, 0, 2, 3) if side > 0 else (0, 2, 1, 0, 3, 2))]
    primitive = {
        "attributes": {
            "POSITION": accessor("<3f", corners, "VEC3", min=[-s / 2 for s in size], max=[s / 2 for s in size]),
            "NORMAL": accessor("<3f", normals, "VEC3"),
        },
        "indices": accessor("<H", indices, "SCALAR"),
        "material": next(i for i, material in enumerate(scene["materials"]) if material["name"] == "Paint"),
    }
    scene["scenes"][scene.get("scene", 0)]["nodes"].append(len(scene["nodes"]))
    scene["nodes"].append({"name": "Shed", "mesh": len(scene["meshes"]), "translation": middle})
    scene["meshes"].append({"name": "Shed", "primitives": [primitive]})

data.extend(b"\0" * (-len(data) % 4))
scene["buffers"][0]["byteLength"] = len(data)
text = json.dumps(scene, separators=(",", ":")).encode()
text += b" " * (-len(text) % 4)

with tempfile.TemporaryDirectory() as folder:
    with open(f"{folder}/test_level.glb", "wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 28 + len(text) + len(data)))
        file.write(struct.pack("<I4s", len(text), b"JSON") + text + struct.pack("<I4s", len(data), b"BIN\0") + data)
    os.mkdir(f"{folder}/out")
    subprocess.run([max(converters, key=os.path.getmtime), f"{folder}/test_level.glb", f"{folder}/out"], cwd=f"{root}/maps", check=True)
    shutil.copytree(f"{folder}/out", f"{install}/data/maps", dirs_exist_ok=True)
print(f"{len(boxes)} boxes added in {install}/data/maps/test_level.oumap")
