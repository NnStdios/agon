#!/usr/bin/env python3
"""Puts ground fog in the built copy of the test map, to look at TODO 12.10 without touching the map.

  zig build --fork=../ousia -Doptimize=ReleaseFast
  python3 doc/research/12.10-try-fog.py
  zig-out/bin/client          then, in the console: render_ground_fog true

Only zig-out changes; `python3 doc/research/12.10-try-fog.py none` takes the fog out again.
Other fogs: any number (up to 4) of X,Y,Z,WIDTH,DEPTH,HEIGHT[,DENSITY], metres, X to Z being the middle of
its floor in the game's axes: Y is up, and players spawn at 0,0,-12 looking along +Z.
`--install FOLDER` before them is for a build with another prefix than zig-out.
"""
import glob, json, os, shutil, struct, subprocess, sys, tempfile

root = os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "../.."))
args = sys.argv[1:]
install = os.path.join(root, "zig-out")
if args[:1] == ["--install"]:
    install, args = os.path.realpath(args[1]), args[2:]
fogs = [] if args == ["none"] else args or ["0,0,-4,24,24,0.6"]

converters = glob.glob(f"{root}/.zig-cache/o/*/assetc_map")
if not converters or not os.path.isdir(f"{install}/data/maps"):
    sys.exit("build Agon first: zig build --fork=../ousia -Doptimize=ReleaseFast")

glb = open(f"{root}/maps/test_level.glb", "rb").read()
length = struct.unpack("<I", glb[12:16])[0]
scene = json.loads(glb[20:20 + length])
for fog in fogs:
    x, y, z, width, depth, height, *density = map(float, fog.split(","))
    extras = {"class": "ground_fog", "size": [width, depth, height]}
    if density:
        extras["density"] = density[0]
    scene["scenes"][scene.get("scene", 0)]["nodes"].append(len(scene["nodes"]))
    scene["nodes"].append({"name": "Fog", "translation": [-x, y, z], "extras": extras})
text = json.dumps(scene).encode()
text += b" " * (-len(text) % 4)
rest = glb[20 + length:]

with tempfile.TemporaryDirectory() as folder:
    with open(f"{folder}/test_level.glb", "wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 20 + len(text) + len(rest)))
        file.write(struct.pack("<I4s", len(text), b"JSON") + text + rest)
    os.mkdir(f"{folder}/out")
    subprocess.run([max(converters, key=os.path.getmtime), f"{folder}/test_level.glb", f"{folder}/out"], cwd=f"{root}/maps", check=True)
    shutil.copy(f"{folder}/out/test_level.oumap", f"{install}/data/maps/test_level.oumap")
print(f"{len(fogs)} fogs in {install}/data/maps/test_level.oumap")
