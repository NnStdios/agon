# Builds assets/dev/test_relief.glb: two brick walls that differ only in
# whether their relief shades itself, to see it on and off. Run with
#   blender --background --factory-startup --python assets/dev/test_relief.py
# As seen from their front, the left one has `relief_shadows` ticked.

import math
import random
import sys
from pathlib import Path

import bpy

sys.path.insert(0, str(Path(__file__).parent))
from dev_materials import height_to_normal, make_image, make_material

OUTPUT = Path(__file__).with_suffix(".glb")

SIZE = 1024
WALL = 2.0
GAP = 0.1
# The rest is per tile of the image, which is 1 m wide.
ROWS = 8
COLUMNS = 4
GROOVE_WIDTH = 0.012
GROOVE_DEPTH = 0.01
EDGE_WIDTH = 0.005
UNEVENNESS = 0.0015

random.seed(1)
brick_tones = [[random.uniform(0.75, 1.1) for _ in range(COLUMNS)] for _ in range(ROWS)]


def brick_at(u, v):
    """The row and column of the brick, and how far inside its edge the point is; negative in a groove."""
    row = math.floor(v * ROWS)
    along = u * COLUMNS + 0.5 * (row % 2)
    column = math.floor(along)
    to_side = (0.5 - abs(along - column - 0.5)) / COLUMNS
    to_top = (0.5 - abs(v * ROWS - row - 0.5)) / ROWS
    return row % ROWS, column % COLUMNS, min(to_side, to_top) - GROOVE_WIDTH / 2


def height(u, v):
    inside = brick_at(u, v)[2]
    rise = min(1.0, max(0.0, inside / EDGE_WIDTH))
    rise = rise * rise * (3 - 2 * rise)
    turn = 2 * math.pi
    waves = math.sin(turn * (9 * u + 2 * v)) * math.sin(turn * (11 * v - 3 * u)) + 0.5 * math.sin(turn * (23 * u + 17 * v))
    return rise * (GROOVE_DEPTH + UNEVENNESS * waves)


def color(u, v):
    row, column, inside = brick_at(u, v)
    if inside < 0:
        return (0.62, 0.6, 0.56, 1)
    tone = brick_tones[row][column]
    return (0.62 * tone, 0.3 * tone, 0.22 * tone, 1)


def add_wall(name, left, material):
    data = bpy.data.meshes.new(name)
    data.from_pydata([(left, 0, 0), (left + WALL, 0, 0), (left + WALL, 0, WALL), (left, 0, WALL)], [], [(0, 1, 2, 3)])
    data.update()
    uv = data.uv_layers.new(name="UVMap")
    for corner, loop in enumerate(data.polygons[0].loop_indices):
        uv.data[loop].uv = ((0, 0), (WALL, 0), (WALL, WALL), (0, WALL))[corner]
    data.materials.append(material)
    bpy.context.collection.objects.link(bpy.data.objects.new(name, data))


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    images = {
        "base": make_image("bricks", SIZE, color),
        "normal": make_image("bricks_normal", SIZE, height_to_normal(height, SIZE, SIZE / 2), data=True),
    }
    shaded = make_material("bricks_relief_shadows", roughness=0.8, **images)
    shaded["relief_shadows"] = True
    add_wall("with_shadows", -WALL - GAP / 2, shaded)
    add_wall("without_shadows", GAP / 2, make_material("bricks", roughness=0.8, **images))
    bpy.ops.export_scene.gltf(filepath=str(OUTPUT), export_format="GLB", export_tangents=True, export_extras=True)


if __name__ == "__main__":
    main()
