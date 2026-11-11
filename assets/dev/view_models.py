# Builds the placeholder first-person weapon models, assets/dev/view_<name>.glb:
# blocks pointing along -Y in Blender, which is +Z in the game, with the top
# of the grip at the origin, which is where the hand holds them. Run with
#   blender --background --factory-startup --python assets/dev/view_models.py

from pathlib import Path

import bpy

FOLDER = Path(__file__).parent

# Base colour, metallic, roughness.
MATERIALS = {
    "gun": ((0.05, 0.05, 0.06, 1), 0.6, 0.45),
    "grip": ((0.09, 0.06, 0.04, 1), 0, 0.8),
    "steel": ((0.6, 0.62, 0.65, 1), 1, 0.3),
}

# Per model: material, then centre and full size of each block, in Blender
# axes, metres.
MODELS = {
    "rifle": (
        ("gun", (0, -0.06, 0), (0.035, 0.26, 0.06)),
        ("gun", (0, -0.31, 0.012), (0.018, 0.26, 0.018)),
        ("grip", (0, 0.04, -0.075), (0.03, 0.05, 0.1)),
        ("gun", (0, -0.08, -0.06), (0.025, 0.05, 0.09)),
        ("grip", (0, 0.13, -0.005), (0.03, 0.12, 0.05)),
    ),
    "pistol": (
        ("gun", (0, -0.05, 0), (0.03, 0.18, 0.04)),
        ("gun", (0, -0.145, -0.002), (0.014, 0.02, 0.014)),
        ("grip", (0, 0.02, -0.065), (0.028, 0.045, 0.1)),
    ),
    "knife": (
        ("grip", (0, 0.01, -0.01), (0.024, 0.11, 0.03)),
        ("gun", (0, -0.05, -0.01), (0.03, 0.012, 0.055)),
        ("steel", (0, -0.155, -0.005), (0.005, 0.2, 0.034)),
    ),
}


def material(name):
    colour, metallic, roughness = MATERIALS[name]
    made = bpy.data.materials.new(name)
    made.use_nodes = True
    made.use_backface_culling = True
    shader = made.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = colour
    shader.inputs["Metallic"].default_value = metallic
    shader.inputs["Roughness"].default_value = roughness
    return made


def build(name, blocks):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    materials = {}
    for material_name, centre, size in blocks:
        if material_name not in materials:
            materials[material_name] = material(material_name)
        bpy.ops.mesh.primitive_cube_add(size=1, location=centre)
        block = bpy.context.object
        block.scale = size
        block.data.materials.append(materials[material_name])
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.transform_apply(location=True, scale=True)
    bpy.ops.object.join()
    bpy.ops.export_scene.gltf(
        filepath=str(FOLDER / f"view_{name}.glb"), export_format="GLB", use_selection=True, export_tangents=True
    )


for model_name, model_blocks in MODELS.items():
    build(model_name, model_blocks)
