# Builds assets/dev/openpbr_spheres.glb: a wall of spheres, each row showing one
# part of OpenPBR, to compare with Cycles. A checker glows behind the glass rows,
# for what they bend, tint, and blur to show. Needs Blender 5.4 and the Ousia
# add-on's source, in ../ousia unless told otherwise. Run with
#   blender --background --factory-startup --python assets/dev/openpbr_spheres.py -- [--ousia <folder>] [--render <image.png>]
# --render draws the same scene in Cycles.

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
parser.add_argument("--render", type=Path)
options = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else [])

sys.path.insert(0, str(HERE))
sys.path.insert(0, str(options.ousia / "tools" / "blender"))
from dev_materials import height_to_normal, make_image

COLUMNS = 5
SPACING = 1.0
RADIUS = 0.42
IMAGE_SIZE = 128
TILES = 8

RED = (0.6, 0.06, 0.04, 1)
GOLD = (0.94, 0.65, 0.26, 1)
WHITE = (0.9, 0.9, 0.9, 1)
BLUE = (0.2, 0.5, 1, 1)
AMBER = (0.6, 0.45, 0.3, 1)
SKIN = (0.8, 0.5, 0.4, 1)
BACKDROP_DISTANCE = 2.5
BACKDROP_TILES = 14


def sweep(first, last):
    return [first + (last - first) * i / (COLUMNS - 1) for i in range(COLUMNS)]


def gray(value):
    return (value, value, value, 1)


def row(name, values, same):
    """Spheres with the same inputs but `name`, which takes each of `values`."""
    return [{**same, name: value} for value in values]


METAL = {"Base Metalness": 1, "Base Color": GOLD}
VALUE_ROWS = {
    "diffuse_roughness": row("Base Diffuse Roughness", sweep(0, 1), {"Base Color": RED, "Specular Weight": 0}),
    "dielectric_roughness": row("Specular Roughness", sweep(0, 1), {"Base Color": RED}),
    "dielectric_ior": row("Specular IOR", sweep(1, 2.5), {"Base Color": RED, "Specular Roughness": 0.2}),
    "specular_weight": row("Specular Weight", sweep(0, 1), {"Base Color": RED, "Specular Roughness": 0.2}),
    "metal_roughness": row("Specular Roughness", sweep(0, 1), METAL),
    "metal_specular_color": row("Specular Color", [(1, 1 - x, 1 - x, 1) for x in sweep(0, 1)], {**METAL, "Specular Roughness": 0.2}),
    "metalness": row("Base Metalness", sweep(0, 1), {"Base Color": GOLD, "Specular Roughness": 0.3}),
    "anisotropy": row("Specular Roughness Anisotropy", sweep(0, 1), {**METAL, "Specular Roughness": 0.4, "turn": 0}),
    "anisotropy_turned": row("turn", sweep(0, math.pi / 2), {**METAL, "Specular Roughness": 0.4, "Specular Roughness Anisotropy": 0.9}),
    "coat_weight": row("Coat Weight", sweep(0, 1), {"Base Color": RED, "Specular Roughness": 0.6}),
    "coat_roughness": row("Coat Roughness", sweep(0, 1), {"Base Color": RED, "Specular Roughness": 0.6, "Coat Weight": 1}),
    "coat_darkening": row("Coat Darkening", sweep(0, 1), {"Base Color": WHITE, "Coat Weight": 1, "Coat Color": (1, 0.6, 0.3, 1)}),
    "fuzz_weight": row("Fuzz Weight", sweep(0, 1), {"Base Color": (0.05, 0.05, 0.2, 1), "Specular Weight": 0, "Fuzz Color": (0.6, 0.6, 1, 1)}),
    "fuzz_roughness": row("Fuzz Roughness", sweep(0.05, 1), {"Base Color": (0.05, 0.05, 0.2, 1), "Specular Weight": 0, "Fuzz Weight": 1}),
    "thin_film_thickness": row("Thin Film Thickness", sweep(0.1, 0.9), {**METAL, "Base Color": WHITE, "Specular Roughness": 0.1, "Thin Film Weight": 1}),
    "transmission_roughness": row("Specular Roughness", sweep(0, 0.8), {"Transmission Weight": 1, "Transmission Color": (0.7, 0.9, 1, 1)}),
    "transmission_depth": row("Transmission Depth", [0.05, 0.1, 0.25, 0.5, 1], {"Transmission Weight": 1, "Transmission Color": BLUE, "Specular Roughness": 0}),
    "transmission_dispersion": row("Transmission Dispersion Scale", sweep(0, 1), {"Transmission Weight": 1, "Specular Roughness": 0}),
    "transmission_scatter": row("Transmission Scatter", [gray(x) for x in sweep(0, 0.95)], {"Transmission Weight": 1, "Transmission Color": AMBER, "Transmission Depth": 0.3, "Specular Roughness": 0}),
    "thin_walled": row("Transmission Weight", sweep(0, 1), {"Geometry Thin Walled": True, "Transmission Color": BLUE, "Specular Roughness": 0, "double_sided": True}),
    "subsurface_weight": row("Subsurface Weight", sweep(0, 1), {"Subsurface Color": (0.9, 0.5, 0.35, 1), "Subsurface Radius": 0.2}),
    "emission": row("Emission Luminance", [0, 0.5, 1, 2, 4], {"Emission Color": (0.2, 0.7, 1, 1), "Base Color": (0, 0, 0, 1)}),
}

# Above the row of images, so the rows below keep their places.
SUBSURFACE = {"Subsurface Weight": 1, "Subsurface Color": SKIN, "Subsurface Radius": 0.02, "Specular Roughness": 0.4}
SUBSURFACE_ROWS = {
    "subsurface_radius": row("Subsurface Radius", [0.005, 0.01, 0.02, 0.05, 0.1], SUBSURFACE),
    "subsurface_color": row("Subsurface Color", [gray(0.2), gray(0.5), gray(0.8), (0.9, 0.8, 0.6, 1), (0.2, 0.6, 0.3, 1)], SUBSURFACE),
    "subsurface_anisotropy": row("Subsurface Scatter Anisotropy", sweep(-0.8, 0.8), {**SUBSURFACE, "Subsurface Radius": 0.05}),
    "skin": row("Subsurface Weight", sweep(0, 1), {**SUBSURFACE, "Base Color": SKIN}),
}


class Sphere:
    """One sphere's material, at `column` of row `row_index`."""

    def __init__(self, mesh, name, row_index, column):
        self.material = bpy.data.materials.new(name)
        self.material.use_backface_culling = True
        self.tree = self.material.node_tree
        self.tree.nodes.clear()
        self.shader = self.add("ShaderNodeBsdfOpenPBR")
        self.link(self.shader.outputs[0], self.add("ShaderNodeOutputMaterial").inputs["Surface"])
        sphere = bpy.data.objects.new(name, mesh)
        sphere.location = ((column - (COLUMNS - 1) / 2) * SPACING, 0, RADIUS + row_index * SPACING)
        # The mesh is one, so its material is the object's.
        sphere.material_slots[0].link = "OBJECT"
        sphere.material_slots[0].material = self.material
        bpy.context.scene.collection.objects.link(sphere)

    def add(self, kind, **settings):
        node = self.tree.nodes.new(kind)
        for name, value in settings.items():
            setattr(node, name, value)
        return node

    def link(self, source, target):
        self.tree.links.new(source, target)

    def set(self, inputs):
        for name, value in inputs.items():
            if name == "turn":
                self.turn_tangent(value)
            elif name == "double_sided":
                # Cycles draws back faces anyway; a thin wall's far side is a sheet of its own.
                self.material.use_backface_culling = not value
            else:
                self.shader.inputs[name].default_value = value

    def turn_tangent(self, radians):
        rotate = self.add("ShaderNodeVectorRotate", rotation_type="AXIS_ANGLE")
        rotate.inputs["Angle"].default_value = radians
        self.link(self.add("ShaderNodeTangent", direction_type="UV_MAP").outputs[0], rotate.inputs["Vector"])
        self.link(self.add("ShaderNodeNewGeometry").outputs["Normal"], rotate.inputs["Axis"])
        self.link(rotate.outputs[0], self.shader.inputs["Geometry Tangent"])

    def texture(self, image):
        return self.add("ShaderNodeTexImage", image=image)


def checker(u, v):
    return (int(u * TILES) + int(v * TILES)) % 2


def bump_height(u, v):
    x = (u * TILES) % 1 - 0.5
    y = (v * TILES) % 1 - 0.5
    return max(0.0, 1 - 8 * (x * x + y * y)) * 0.03


class Images:
    def __init__(self):
        self.color = make_image("color", IMAGE_SIZE, lambda u, v: (u, v, 0.2, 1))
        # Nothing, roughness, metalness.
        self.packed = make_image("packed", IMAGE_SIZE, lambda u, v: (0, 0.1 + 0.8 * u, checker(u, v), 1), data=True)
        self.normal = make_image("normal", IMAGE_SIZE, height_to_normal(bump_height, IMAGE_SIZE, IMAGE_SIZE / 2), data=True)
        self.mask = make_image("mask", IMAGE_SIZE, lambda u, v: (0.1, 0.5, 0.1, checker(u, v)), alpha=True)
        self.weight = make_image("weight", IMAGE_SIZE, lambda u, v: (*[checker(u, v)] * 3, 1), data=True)


def color_image(sphere, images):
    sphere.link(sphere.texture(images.color).outputs["Color"], sphere.shader.inputs["Base Color"])


def packed_image(sphere, images):
    sphere.set({"Base Color": GOLD})
    separate = sphere.add("ShaderNodeSeparateColor")
    sphere.link(sphere.texture(images.packed).outputs["Color"], separate.inputs[0])
    sphere.link(separate.outputs["Green"], sphere.shader.inputs["Specular Roughness"])
    sphere.link(separate.outputs["Blue"], sphere.shader.inputs["Base Metalness"])


def normal_image(sphere, images):
    sphere.set({**METAL, "Specular Roughness": 0.3})
    normal_map = sphere.add("ShaderNodeNormalMap")
    sphere.link(sphere.texture(images.normal).outputs["Color"], normal_map.inputs["Color"])
    sphere.link(normal_map.outputs[0], sphere.shader.inputs["Geometry Normal"])


def mask_image(sphere, images):
    sphere.material.use_backface_culling = False
    texture = sphere.texture(images.mask)
    cutoff = sphere.add("ShaderNodeMath", operation="GREATER_THAN")
    cutoff.inputs[1].default_value = 0.5
    sphere.link(texture.outputs["Color"], sphere.shader.inputs["Base Color"])
    sphere.link(texture.outputs["Alpha"], cutoff.inputs[0])
    sphere.link(cutoff.outputs[0], sphere.shader.inputs["Geometry Opacity"])


def coat_image(sphere, images):
    sphere.set({"Base Color": RED, "Specular Roughness": 0.7})
    sphere.link(sphere.texture(images.weight).outputs["Color"], sphere.shader.inputs["Coat Weight"])


IMAGE_ROW = [color_image, packed_image, normal_image, mask_image, coat_image]


def add_backdrop(first_row, last_row):
    """A glowing checker behind rows `first_row` to `last_row`, the same lit or not."""
    height = (last_row - first_row + 2) * SPACING
    bpy.ops.mesh.primitive_plane_add(size=1, calc_uvs=True)
    backdrop = bpy.context.object
    backdrop.name = "backdrop"
    backdrop.scale = (height, height, 1)
    backdrop.rotation_euler = (math.pi / 2, 0, 0)
    backdrop.location = (0, BACKDROP_DISTANCE, RADIUS + (first_row + last_row) / 2 * SPACING)
    material = bpy.data.materials.new("backdrop")
    material.use_backface_culling = True
    nodes = material.node_tree.nodes
    nodes.clear()
    shader = nodes.new("ShaderNodeBsdfOpenPBR")
    shader.inputs["Base Weight"].default_value = 0
    shader.inputs["Specular Weight"].default_value = 0
    shader.inputs["Emission Luminance"].default_value = 1
    squares = make_image("backdrop", IMAGE_SIZE, lambda u, v: gray(0.9 if (int(u * BACKDROP_TILES) + int(v * BACKDROP_TILES)) % 2 else 0.05))
    texture = nodes.new("ShaderNodeTexImage")
    texture.image = squares
    material.node_tree.links.new(texture.outputs["Color"], shader.inputs["Emission Color"])
    material.node_tree.links.new(shader.outputs[0], nodes.new("ShaderNodeOutputMaterial").inputs["Surface"])
    backdrop.data.materials.append(material)


def make_sphere_mesh():
    bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=16, radius=RADIUS, calc_uvs=True)
    sphere = bpy.context.object
    bpy.ops.object.shade_smooth()
    mesh = sphere.data
    mesh.name = "sphere"
    mesh.materials.append(None)
    bpy.data.objects.remove(sphere)
    return mesh


def add_rows(rows, first_index, sphere_mesh):
    for row_index, (row_name, spheres) in enumerate(rows.items(), first_index):
        for column, inputs in enumerate(spheres):
            Sphere(sphere_mesh, f"{row_name}_{column}", row_index, column).set(inputs)


def add_lighting(row_count):
    """For Cycles only; nothing of it is exported."""
    scene = bpy.context.scene
    world = bpy.data.worlds.new("sky")
    scene.world = world
    background = next(node for node in world.node_tree.nodes if node.type == "BACKGROUND")
    background.inputs["Color"].default_value = (0.4, 0.45, 0.5, 1)
    sun = bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))
    sun.data.energy = 3
    sun.rotation_euler = (math.radians(50), math.radians(20), 0)
    scene.collection.objects.link(sun)
    camera = bpy.data.objects.new("camera", bpy.data.cameras.new("camera"))
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = row_count * SPACING
    camera.location = (0, -20, row_count * SPACING / 2 - SPACING / 2 + RADIUS)
    camera.rotation_euler = (math.pi / 2, 0, 0)
    scene.collection.objects.link(camera)
    scene.camera = camera


def render(path, row_count):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 64
    scene.render.resolution_x = COLUMNS * 100
    scene.render.resolution_y = row_count * 100
    scene.view_settings.view_transform = "Standard"
    scene.render.filepath = str(path.resolve())
    bpy.ops.render.render(write_still=True)


bpy.ops.wm.read_factory_settings(use_empty=True)
addon_utils.enable("ousia", default_set=True)
sphere_mesh = make_sphere_mesh()
add_rows(VALUE_ROWS, 0, sphere_mesh)
glass_rows = [index for index, name in enumerate(VALUE_ROWS) if name.startswith(("transmission", "thin_walled"))]
add_backdrop(glass_rows[0], glass_rows[-1])
made_images = Images()
for column, build in enumerate(IMAGE_ROW):
    build(Sphere(sphere_mesh, build.__name__, len(VALUE_ROWS), column), made_images)
add_rows(SUBSURFACE_ROWS, len(VALUE_ROWS) + 1, sphere_mesh)
row_count = len(VALUE_ROWS) + 1 + len(SUBSURFACE_ROWS)
add_lighting(row_count)
bpy.ops.export_scene.gltf(filepath=str(OUTPUT), export_tangents=True)
if options.render:
    render(options.render, row_count)
