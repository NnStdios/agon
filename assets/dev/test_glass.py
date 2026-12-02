# Builds assets/dev/test_glass.glb: glass for the test level, to see what it
# bends, tints, and puts in order. Needs Blender 5.4 and the Ousia add-on's
# source, in ../ousia unless told otherwise. Run with
#   blender --background --factory-startup --python assets/dev/test_glass.py -- [--ousia <folder>]
# Two windows stand one behind the other between the origin and the spawn, which
# is toward +Y, with a torus and two crossing panes to their side, toward -X:
# the game's +X, past the test crate.

import argparse
import math
import sys
from pathlib import Path

import addon_utils
import bpy

HERE = Path(__file__).parent
OUTPUT = Path(__file__).with_suffix(".glb")

parser = argparse.ArgumentParser()
parser.add_argument("--ousia", type=Path, default=HERE.parent.parent.parent / "ousia")
options = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else [])
sys.path.insert(0, str(options.ousia / "tools" / "blender"))

PANE_THICKNESS = 0.02
WINDOW_SIZE = (2.4, 2.0)
# Distances toward the spawn of the two windows.
WINDOW_DISTANCES = (1.0, 1.5)
TORUS_CENTER = (-6.2, 0, 1.0)
CROSSING_CENTER = (-8.6, 0, 1.0)
CROSSING_SIZE = (1.4, 1.6)


def glass(name, color, depth, roughness=0.0):
    """An OpenPBR material letting all light through, tinted `color` after `depth` m."""
    material = bpy.data.materials.new(name)
    material.use_backface_culling = True
    nodes = material.node_tree.nodes
    nodes.clear()
    shader = nodes.new("ShaderNodeBsdfOpenPBR")
    shader.inputs["Transmission Weight"].default_value = 1
    shader.inputs["Transmission Color"].default_value = (*color, 1)
    shader.inputs["Transmission Depth"].default_value = depth
    shader.inputs["Specular Roughness"].default_value = roughness
    material.node_tree.links.new(shader.outputs[0], nodes.new("ShaderNodeOutputMaterial").inputs["Surface"])
    return material


def box(name, size, location, turn, material):
    """A box `size` (width, thickness, height) wide, standing turned `turn` radians about Z."""
    bpy.ops.mesh.primitive_cube_add(size=1, location=location, rotation=(0, 0, turn))
    cube = bpy.context.object
    cube.name = name
    cube.scale = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    cube.data.materials.append(material)


def torus(material):
    bpy.ops.mesh.primitive_torus_add(location=TORUS_CENTER, rotation=(math.pi / 2, 0, 0), major_radius=0.6, minor_radius=0.18, major_segments=48, minor_segments=16)
    ring = bpy.context.object
    ring.name = "torus"
    bpy.ops.object.shade_smooth()
    ring.data.materials.append(material)


bpy.ops.wm.read_factory_settings(use_empty=True)
addon_utils.enable("ousia", default_set=True)
window_glass = glass("window", (0.85, 0.95, 0.9), 0.05)
for index, distance in enumerate(WINDOW_DISTANCES):
    box(f"window_{index}", (WINDOW_SIZE[0], PANE_THICKNESS, WINDOW_SIZE[1]), (0, distance, WINDOW_SIZE[1] / 2), 0, window_glass)
torus(glass("torus", (0.3, 0.6, 1.0), 0.3))
crossing_size = (CROSSING_SIZE[0], PANE_THICKNESS * 2, CROSSING_SIZE[1])
box("crossing_blue", crossing_size, CROSSING_CENTER, math.pi / 4, glass("crossing_blue", (0.3, 0.5, 1.0), 0.04))
box("crossing_amber", crossing_size, CROSSING_CENTER, -math.pi / 4, glass("crossing_amber", (1.0, 0.6, 0.2), 0.04))
bpy.ops.export_scene.gltf(filepath=str(OUTPUT))
