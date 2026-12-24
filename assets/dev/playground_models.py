# Builds the models that stand in the playground's booths, beside this file:
# playground_materials.glb, playground_glass.glb, playground_skin.glb, and
# playground_ball.glb.
# Needs Blender 5.4 and the Ousia add-on's source, in ../ousia unless told
# otherwise. Run with
#   blender --background --factory-startup --python assets/dev/playground_models.py -- [--ousia <folder>]
# Their front is toward -Y. playground.py, which builds the map around them,
# reads where things stand from here.

import argparse
import math
import sys
from pathlib import Path

import addon_utils
import bpy
import numpy

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE))
from dev_materials import array_image, height_to_normal, make_image, make_material, noise, normals_of

RED = (0.6, 0.06, 0.04, 1)
GOLD = (0.94, 0.65, 0.26, 1)
WHITE = (0.9, 0.9, 0.9, 1)
NAVY = (0.05, 0.05, 0.2, 1)
STEPS = 5


def sweep(first, last):
    return [first + (last - first) * i / (STEPS - 1) for i in range(STEPS)]


def row(name, values, **same):
    """Inputs of five spheres, alike but for `name`; "_" in `same` stands for a space."""
    shared = {key.replace("_", " "): value for key, value in same.items()}
    return [{**shared, name: value} for value in values]


# Two banks of rows, top to bottom: what the sign under each says, and its spheres.
MATERIAL_BANKS = [
    [
        ("Plain, smooth to rough", row("Specular Roughness", sweep(0, 1), Base_Color=RED)),
        ("Metal, smooth to rough", row("Specular Roughness", sweep(0, 1), Base_Color=GOLD, Base_Metalness=1)),
        ("Plain to metal", row("Base Metalness", sweep(0, 1), Base_Color=GOLD, Specular_Roughness=0.3)),
        ("Brushed metal, more and more", row("Specular Roughness Anisotropy", sweep(0, 1), Base_Color=GOLD, Base_Metalness=1, Specular_Roughness=0.4)),
        ("Varnish, none to full", row("Coat Weight", sweep(0, 1), Base_Color=RED, Specular_Roughness=0.6)),
        ("Varnish, smooth to rough", row("Coat Roughness", sweep(0, 1), Base_Color=RED, Specular_Roughness=0.6, Coat_Weight=1)),
    ],
    [
        ("Velvet, none to full", row("Fuzz Weight", sweep(0, 1), Base_Color=NAVY, Specular_Weight=0, Fuzz_Color=(0.6, 0.6, 1, 1))),
        ("Soap film, thin to thick", row("Thin Film Thickness", sweep(0.1, 0.9), Base_Color=WHITE, Base_Metalness=1, Specular_Roughness=0.1, Thin_Film_Weight=1)),
        ("Denser and denser", row("Specular IOR", sweep(1, 2.5), Base_Color=RED, Specular_Roughness=0.2)),
        ("Tinted varnish, darker and darker", row("Coat Darkening", sweep(0, 1), Base_Color=WHITE, Coat_Weight=1, Coat_Color=(1, 0.6, 0.3, 1))),
        ("Glowing, off to bright", row("Emission Luminance", [0, 0.5, 1, 2, 4], Emission_Color=(0.2, 0.7, 1, 1), Base_Color=(0, 0, 0, 1))),
        ("Images: colour, metal, bumps, holes, varnish", None),
    ],
]
# The top row has to clear the beam over the booth's front, 2.8 m up.
SPHERE_RADIUS = 0.155
SPHERE_SPACING = 0.46
ROW_SPACING = 0.435
LOWEST_ROW = 0.3
# Middle of each bank, X.
BANK_CENTERS = (-3.05, -0.1)

# The glass panes, left to right: the name on the sign, and the material's inputs.
PANE_SIZE = (1.0, 0.04, 1.9)
PANE_SPACING = 1.2
FIRST_PANE = -3.9
PANES = [
    ("Clear", {}),
    ("Tinted", {"Transmission Color": (0.35, 0.75, 0.5, 1), "Transmission Depth": 0.06}),
    ("Frosted", {"Specular Roughness": 0.35}),
    ("Thin sheet", {"Geometry Thin Walled": True, "Transmission Color": (0.35, 0.6, 1, 1)}),
    ("Murky", {"Transmission Color": (0.6, 0.45, 0.3, 1), "Transmission Depth": 0.05, "Transmission Scatter": (0.5, 0.5, 0.5, 1)}),
]
# Glass on stands in front of them: name, X, and what builds it.
GLASS_STAND_HEIGHT = 0.75
GLASS_STANDS = [("Prism", -3.9), ("Ball", -2.7), ("Ring", -1.5), ("Block", -0.3), ("Crossed", 0.9)]
# How far in front of the panes the stands are.
GLASS_STAND_DISTANCE = 2.0

# Pairs on stands, with and without light spreading inside: name and the X of both.
SKIN_STAND_HEIGHT = 1.0
SKIN_PAIRS = [("Skin", (-4.0, -3.1)), ("Wax", (-1.9, -1.2)), ("Jade", (-0.1, 0.8))]
CANDLE_HEIGHT = 0.5
LEAF_X = 1.75

# As in modules/playground/bodies.zon.
BALL_RADIUS = 0.18


def openpbr(name, inputs, double_sided=False):
    material = bpy.data.materials.new(name)
    material.use_backface_culling = not double_sided
    nodes = material.node_tree.nodes
    nodes.clear()
    shader = nodes.new("ShaderNodeBsdfOpenPBR")
    for key, value in inputs.items():
        shader.inputs[key].default_value = value
    material.node_tree.links.new(shader.outputs[0], nodes.new("ShaderNodeOutputMaterial").inputs["Surface"])
    return material


def glass(name, inputs):
    thin = inputs.get("Geometry Thin Walled", False)
    return openpbr(name, {"Transmission Weight": 1, "Specular Roughness": 0, **inputs}, double_sided=thin)


def adopt(name, material, location, turn=(0, 0, 0), smooth=False):
    """Names, places, and dresses what an operator just made."""
    made = bpy.context.object
    made.name = name
    made.location = location
    made.rotation_euler = turn
    if smooth:
        bpy.ops.object.shade_smooth()
    made.data.materials.clear()
    made.data.materials.append(material)
    return made


def box(name, material, center, size, turn=0):
    bpy.ops.mesh.primitive_cube_add(size=1)
    made = adopt(name, material, center, (0, 0, turn))
    made.scale = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    return made


def ball(name, material, center, radius):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=24, radius=radius, calc_uvs=True)
    return adopt(name, material, center, smooth=True)


def image_materials():
    """The row of images, each driving one part of a material."""
    tiles = 8

    def checker(u, v):
        return (int(u * tiles) + int(v * tiles)) % 2

    def bump(u, v):
        x = (u * tiles) % 1 - 0.5
        y = (v * tiles) % 1 - 0.5
        return max(0.0, 1 - 8 * (x * x + y * y)) * 0.03

    size = 128
    color = make_image("color", size, lambda u, v: (u, v, 0.2, 1))
    packed = make_image("packed", size, lambda u, v: (0, 0.1 + 0.8 * u, checker(u, v), 1), data=True)
    normal = make_image("normal", size, height_to_normal(bump, size, size / 2), data=True)
    holes = make_image("holes", size, lambda u, v: (0.1, 0.5, 0.1, checker(u, v)), alpha=True)
    varnish = openpbr("images_varnish", {"Base Color": RED, "Specular Roughness": 0.7})
    nodes = varnish.node_tree.nodes
    weight = nodes.new("ShaderNodeTexImage")
    weight.image = make_image("varnish", size, lambda u, v: (*[checker(u, v)] * 3, 1), data=True)
    shader = next(node for node in nodes if node.bl_idname == "ShaderNodeBsdfOpenPBR")
    varnish.node_tree.links.new(weight.outputs["Color"], shader.inputs["Coat Weight"])
    holed = make_material("images_holes", base=holes, mask=True)
    holed.use_backface_culling = False
    return [
        make_material("images_color", base=color),
        make_material("images_metal", metallic_roughness=packed, color=GOLD),
        make_material("images_bumps", normal=normal, color=GOLD, metallic=1, roughness=0.3),
        holed,
        varnish,
    ]


def row_height(index):
    """Middle of row `index` of a bank, 0 at the top."""
    rows = len(MATERIAL_BANKS[0])
    return LOWEST_ROW + SPHERE_RADIUS + (rows - 1 - index) * ROW_SPACING


def build_materials():
    for bank, rows in enumerate(MATERIAL_BANKS):
        for index, (_, spheres) in enumerate(rows):
            if spheres:
                materials = [openpbr(f"bank_{bank}_row_{index}_{i}", inputs) for i, inputs in enumerate(spheres)]
            else:
                materials = image_materials()
            for column, material in enumerate(materials):
                x = BANK_CENTERS[bank] + (column - (STEPS - 1) / 2) * SPHERE_SPACING
                ball(material.name, material, (x, 0, row_height(index)), SPHERE_RADIUS)


def build_glass():
    for index, (name, inputs) in enumerate(PANES):
        x = FIRST_PANE + index * PANE_SPACING
        center = (x, 0, 0.1 + PANE_SIZE[2] / 2)
        if inputs.get("Geometry Thin Walled"):
            bpy.ops.mesh.primitive_plane_add(size=1)
            sheet = adopt(name, glass(name, inputs), center, (math.pi / 2, 0, 0))
            sheet.scale = (PANE_SIZE[0], PANE_SIZE[2], 1)
        else:
            box(name, glass(name, inputs), center, PANE_SIZE)
    y = -GLASS_STAND_DISTANCE
    at = dict(GLASS_STANDS)
    top = GLASS_STAND_HEIGHT
    bpy.ops.mesh.primitive_cylinder_add(vertices=3, radius=0.24, depth=0.7)
    adopt("prism", glass("prism", {"Transmission Dispersion Scale": 1, "Transmission Dispersion Abbe Number": 20}), (at["Prism"], y, top + 0.35), (0, 0, 0.3))
    ball("ball", glass("ball", {}), (at["Ball"], y, top + 0.3), 0.3)
    bpy.ops.mesh.primitive_torus_add(major_radius=0.25, minor_radius=0.09, major_segments=64, minor_segments=24)
    adopt("ring", glass("ring", {"Transmission Color": (0.3, 0.6, 1, 1), "Transmission Depth": 0.15}), (at["Ring"], y, top + 0.34), (math.pi / 2, 0, 0.5), smooth=True)
    box("block", glass("block", {"Transmission Color": (0.9, 0.5, 0.55, 1), "Transmission Depth": 0.3}), (at["Block"], y, top + 0.25), (0.45, 0.45, 0.5), 0.4)
    crossed = (0.7, 0.04, 0.7)
    for name, color, turn in (("crossed_blue", (0.3, 0.5, 1, 1), 0.8), ("crossed_amber", (1, 0.6, 0.2, 1), -0.8)):
        box(name, glass(name, {"Transmission Color": color, "Transmission Depth": 0.05}), (at["Crossed"], y, top + 0.35), crossed, turn)


def melt(name, material, voxel, smoothing):
    """Joins the selected shapes into one closed skin."""
    if len(bpy.context.selected_objects) > 1:
        bpy.ops.object.join()
    made = bpy.context.object
    remesh = made.modifiers.new("remesh", "REMESH")
    remesh.mode = "VOXEL"
    remesh.voxel_size = voxel
    smooth = made.modifiers.new("smooth", "SMOOTH")
    smooth.iterations = smoothing
    # Flat parts need fewer triangles than the voxels gave them.
    thin_out = made.modifiers.new("thin_out", "DECIMATE")
    thin_out.ratio = 0.35
    for modifier in list(made.modifiers):
        bpy.ops.object.modifier_apply(modifier=modifier.name)
    bpy.ops.object.shade_smooth()
    made.name = name
    made.data.materials.clear()
    made.data.materials.append(material)
    return made


def add_balls(balls):
    """Overlapping balls, each (centre, radii, turn), left selected."""
    bpy.ops.object.select_all(action="DESELECT")
    made = []
    for center, radii, turn in balls:
        bpy.ops.mesh.primitive_uv_sphere_add(segments=40, ring_count=24, radius=1, location=center, rotation=turn)
        bpy.context.object.scale = radii
        made.append(bpy.context.object)
    for part in made:
        part.select_set(True)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)


def head(name, material, location):
    """Twice life size, facing -Y, standing on its neck at the origin."""
    balls = [
        # Skull, face, neck, and shoulders.
        ((0, 0.035, 0.4), (0.15, 0.185, 0.155), (0, 0, 0)),
        ((0, -0.035, 0.315), (0.115, 0.13, 0.15), (0, 0, 0)),
        ((0, 0.04, 0.16), (0.075, 0.08, 0.2), (0, 0, 0)),
        ((0, 0.04, 0.03), (0.21, 0.13, 0.07), (0, 0, 0)),
        # Brow, nose, mouth, and chin.
        ((0, -0.095, 0.39), (0.095, 0.065, 0.035), (0, 0, 0)),
        ((0, -0.163, 0.325), (0.02, 0.035, 0.05), (0.35, 0, 0)),
        ((0, -0.145, 0.253), (0.036, 0.024, 0.02), (0, 0, 0)),
        ((0, -0.12, 0.205), (0.05, 0.045, 0.035), (0, 0, 0)),
    ]
    for side in (1, -1):
        # An ear: a thin plate standing off the head, with a rolled edge.
        balls.append(((side * 0.17, 0.05, 0.355), (0.05, 0.013, 0.07), (0, 0, side * 0.6)))
        balls.append(((side * 0.2, 0.07, 0.38), (0.011, 0.013, 0.045), (0, side * -0.3, 0)))
    add_balls(balls)
    made = melt(name, material, 0.005, 10)
    made.location = location
    return made


def candle(name, material, location):
    bpy.ops.object.select_all(action="DESELECT")
    bpy.ops.mesh.primitive_cylinder_add(vertices=48, radius=0.11, depth=CANDLE_HEIGHT, location=(0, 0, CANDLE_HEIGHT / 2))
    body = bpy.context.object
    drips = [((0.105 * math.cos(a), 0.105 * math.sin(a), CANDLE_HEIGHT - length / 2), (0.02, 0.02, length / 2 + 0.02), (0, 0, 0)) for a, length in ((-2.2, 0.2), (-1.4, 0.31), (-0.6, 0.15), (0.6, 0.25), (2.0, 0.2), (3.0, 0.3))]
    drips.append(((0, 0, CANDLE_HEIGHT), (0.112, 0.112, 0.02), (0, 0, 0)))
    add_balls(drips)
    body.select_set(True)
    made = melt(name, material, 0.006, 3)
    made.location = location
    return made


def monkey(name, material, location):
    bpy.ops.object.select_all(action="DESELECT")
    bpy.ops.mesh.primitive_monkey_add(size=0.5)
    made = bpy.context.object
    subdivide = made.modifiers.new("subdivide", "SUBSURF")
    subdivide.levels = 2
    bpy.ops.object.modifier_apply(modifier=subdivide.name)
    made = melt(name, material, 0.008, 2)
    made.location = (location[0], location[1], location[2] + 0.25)
    return made


def leaf_material():
    """Light comes through the blade, less through its veins."""
    size = 512
    t, s = numpy.meshgrid((numpy.arange(size) + 0.5) / size, (numpy.arange(size) + 0.5) / size * 2 - 1, indexing="ij")
    side = numpy.abs(s)
    rib = numpy.clip(1 - side / (0.05 * (1.15 - t)), 0, 1)
    # Side veins climb as they leave the rib.
    along = (t - 0.28 * side) * 11
    from_vein = numpy.abs(along - numpy.round(along))
    veins = numpy.clip(1 - from_vein / (0.09 * (1.2 - side)), 0, 1) * numpy.clip(1.1 - side, 0, 1)
    fine = numpy.clip(1 - numpy.abs(noise(size, 11, 1.1, low=12, high=90)) / 0.18, 0, 1)
    vein = numpy.clip(numpy.maximum(rib, 0.75 * veins) + 0.2 * fine, 0, 1)[:, :, None]
    blotches = (1 + 0.1 * noise(size, 12, 1.4, low=2, high=40))[:, :, None]
    lit = numpy.array((0.33, 0.52, 0.07)) * blotches * (1 - vein) + numpy.array((0.5, 0.6, 0.22)) * vein
    through = numpy.array((0.55, 0.78, 0.08)) * blotches * (1 - 0.65 * vein)
    height = 0.0012 * vein[:, :, 0]
    # Subsurface light turns forward in a leaf: most of it leaves by the other side.
    material = openpbr("leaf", {"Geometry Thin Walled": True, "Subsurface Weight": 0.9, "Subsurface Scatter Anisotropy": 0.35, "Specular Roughness": 0.65, "Specular Weight": 0.5}, double_sided=True)
    nodes, links = material.node_tree.nodes, material.node_tree.links
    shader = next(node for node in nodes if node.bl_idname == "ShaderNodeBsdfOpenPBR")
    for key, image in (("Base Color", array_image("leaf_color", lit)), ("Subsurface Color", array_image("leaf_through", through))):
        node = nodes.new("ShaderNodeTexImage")
        node.image = image
        links.new(node.outputs["Color"], shader.inputs[key])
    bumps = nodes.new("ShaderNodeTexImage")
    bumps.image = array_image("leaf_normal", normals_of(height, 0.4), data=True)
    turned = nodes.new("ShaderNodeNormalMap")
    links.new(bumps.outputs["Color"], turned.inputs["Color"])
    links.new(turned.outputs["Normal"], next(socket for socket in shader.inputs if socket.name in ("Normal", "Geometry Normal")))
    return material


def leaf(name, material, location):
    """A curved leaf standing up, with no thickness."""
    columns, rows = 8, 24
    vertices = []
    faces = []
    for r in range(rows + 1):
        t = r / rows
        width = 0.2 * math.sin(math.pi * t ** 0.8) * (1 - 0.15 * t)
        for c in range(columns + 1):
            s = c / columns * 2 - 1
            vertices.append((s * width, 0.05 * abs(s) - 0.25 * (t - 0.4) ** 2, t * 0.6))
    for r in range(rows):
        for c in range(columns):
            first = r * (columns + 1) + c
            faces.append((first, first + 1, first + columns + 2, first + columns + 1))
    data = bpy.data.meshes.new(name)
    data.from_pydata(vertices, [], faces)
    uv = data.uv_layers.new(name="UVMap")
    for polygon in data.polygons:
        polygon.use_smooth = True
        for loop in polygon.loop_indices:
            row, column = divmod(data.loops[loop].vertex_index, columns + 1)
            uv.data[loop].uv = (column / columns, row / rows)
    data.materials.append(material)
    made = bpy.data.objects.new(name, data)
    made.location = location
    bpy.context.scene.collection.objects.link(made)


def build_skin():
    looks = {
        "Skin": (head, (0.8, 0.5, 0.4, 1), 0.012, 0.4),
        "Wax": (candle, (0.95, 0.85, 0.65, 1), 0.03, 0.35),
        "Jade": (monkey, (0.25, 0.65, 0.4, 1), 0.02, 0.15),
    }
    for name, (left, right) in SKIN_PAIRS:
        shape, color, radius, roughness = looks[name]
        inside = {"Subsurface Weight": 1, "Subsurface Color": color, "Subsurface Radius": radius}
        plain = {"Base Color": color, "Specular Roughness": roughness}
        shape(f"{name}_inside", openpbr(f"{name}_inside", {**plain, **inside}), (left, 0, SKIN_STAND_HEIGHT))
        shape(f"{name}_plain", openpbr(f"{name}_plain", plain), (right, 0, SKIN_STAND_HEIGHT))
    leaf("leaf", leaf_material(), (LEAF_X, 0, SKIN_STAND_HEIGHT))


def build_ball():
    """The ball the playground's scripts drop, striped so that it is seen to roll."""
    stripes = make_image("stripes", 64, lambda u, v: (0.9, 0.35, 0.1, 1) if int(u * 8) % 2 else (0.9, 0.88, 0.8, 1))
    bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, radius=BALL_RADIUS, calc_uvs=True)
    adopt("ball", make_material("ball", base=stripes, roughness=0.4), (0, 0, 0), smooth=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ousia", type=Path, default=HERE.parent.parent.parent / "ousia")
    options = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else [])
    sys.path.insert(0, str(options.ousia / "tools" / "blender"))
    for name, build in (("materials", build_materials), ("glass", build_glass), ("skin", build_skin), ("ball", build_ball)):
        bpy.ops.wm.read_factory_settings(use_empty=True)
        addon_utils.enable("ousia", default_set=True)
        build()
        bpy.ops.export_scene.gltf(filepath=str(HERE / f"playground_{name}.glb"), export_tangents=name == "materials")


if __name__ == "__main__":
    main()
