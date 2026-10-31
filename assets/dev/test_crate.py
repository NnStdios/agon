# Builds assets/dev/test_crate.glb: a crate that shows every material input
# on a static model, with a screen on top and a grate standing on it. Run with
#   blender --background --factory-startup --python assets/dev/test_crate.py
# Four rows of bolts cross its sides: paint below, bare metal plates above.

import math
import sys
from pathlib import Path

import bpy

sys.path.insert(0, str(Path(__file__).parent))
from dev_materials import height_to_normal, make_image, make_material

OUTPUT = Path(__file__).with_suffix(".glb")

SIZE = 256
PLATE_LINE = 0.5
BOLTS = 4


def bolt_height(u, v):
    x = (u * BOLTS) % 1 - 0.5
    y = (v * BOLTS) % 1 - 0.5
    return max(0.0, 1 - 20 * (x * x + y * y)) * 0.06 + (0.03 if v >= PLATE_LINE else 0.0)


def side_color(u, v):
    if v >= PLATE_LINE:
        return (0.75, 0.76, 0.8, 1)
    return (0.55, 0.16, 0.08, 1)


def side_metal_rough(u, v):
    # Glossier in vertical bands on the metal, so its highlights break up.
    if v >= PLATE_LINE:
        return (0, 0.2 + 0.15 * math.sin(u * 40), 1, 1)
    return (0, 0.7, 0, 1)


def screen_color(u, v):
    return (0.02, 0.02, 0.02, 1)


def screen_glow(u, v):
    lit = (v * 8) % 1 < 0.5 and 0.1 < u < 0.9
    return (0.1, 1, 0.4, 1) if lit else (0, 0, 0, 1)


def grate_color(u, v):
    solid = (u * 8) % 1 < 0.3 or (v * 8) % 1 < 0.3
    return (0.2, 0.2, 0.22, 1 if solid else 0)


def add_box(mesh_name, material_index_of_face):
    half = 0.4
    vertices = [(x * half, y * half, half + z * half) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    data = bpy.data.meshes.new(mesh_name)
    data.from_pydata(vertices, [], faces)
    data.update()
    uv = data.uv_layers.new(name="UVMap")
    for polygon in data.polygons:
        polygon.material_index = material_index_of_face(polygon)
        for corner, loop in enumerate(polygon.loop_indices):
            uv.data[loop].uv = ((0, 0), (1, 0), (1, 1), (0, 1))[corner]
    return data


def add_grate():
    data = bpy.data.meshes.new("grate")
    half = 0.3
    data.from_pydata([(-half, 0, 0.8), (half, 0, 0.8), (half, 0, 1.3), (-half, 0, 1.3)], [], [(0, 1, 2, 3)])
    data.update()
    uv = data.uv_layers.new(name="UVMap")
    for corner, loop in enumerate(data.polygons[0].loop_indices):
        uv.data[loop].uv = ((0, 0), (1, 0), (1, 1), (0, 1))[corner]
    material = make_material("grate", base=make_image("crate_grate", SIZE, grate_color, alpha=True), mask=True, metallic=1, roughness=0.4)
    material.use_backface_culling = False
    data.materials.append(material)
    grate = bpy.data.objects.new("grate", data)
    bpy.context.collection.objects.link(grate)


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sides = make_material(
        "sides",
        base=make_image("crate_sides", SIZE, side_color),
        normal=make_image("crate_sides_normal", SIZE, height_to_normal(bolt_height, SIZE, 40), data=True),
        metallic_roughness=make_image("crate_sides_metal_rough", SIZE, side_metal_rough, data=True),
    )
    screen = make_material(
        "screen",
        base=make_image("crate_screen", SIZE, screen_color),
        emission=make_image("crate_screen_glow", SIZE, screen_glow),
        emission_strength=3,
        roughness=0.3,
    )
    data = add_box("crate", lambda polygon: 1 if polygon.normal.z > 0.5 else 0)
    data.materials.append(sides)
    data.materials.append(screen)
    crate = bpy.data.objects.new("crate", data)
    bpy.context.collection.objects.link(crate)
    add_grate()
    bpy.ops.export_scene.gltf(filepath=str(OUTPUT), export_format="GLB", export_tangents=True)


main()
