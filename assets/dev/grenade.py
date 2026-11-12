# Builds the placeholder grenade, assets/dev/grenade.glb: a faceted ball
# centred on the origin, which is where its physics body is, with a cap and
# a lever on top so its tumbling shows. The same model is seen in the hand
# and in flight. Run with
#   blender --background --factory-startup --python assets/dev/grenade.py

from pathlib import Path

import bpy

FOLDER = Path(__file__).parent
# Matches `radius_metres` in modules/grenades/bodies.zon.
RADIUS = 0.045

# Base colour, metallic, roughness.
MATERIALS = {
    "shell": ((0.07, 0.11, 0.05, 1), 0.2, 0.6),
    "steel": ((0.6, 0.62, 0.65, 1), 1, 0.3),
}

# Material, then centre and full size of each block on top of the ball, in
# Blender axes, metres.
BLOCKS = (
    ("steel", (0, 0, 0.052), (0.028, 0.028, 0.024)),
    ("steel", (0.022, 0, 0.04), (0.008, 0.02, 0.06)),
)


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


bpy.ops.wm.read_factory_settings(use_empty=True)
materials = {name: material(name) for name in MATERIALS}
bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=2, radius=RADIUS)
bpy.context.object.data.materials.append(materials["shell"])
for material_name, centre, size in BLOCKS:
    bpy.ops.mesh.primitive_cube_add(size=1, location=centre)
    block = bpy.context.object
    block.scale = size
    block.data.materials.append(materials[material_name])
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.transform_apply(location=True, scale=True)
bpy.ops.object.join()
bpy.ops.export_scene.gltf(
    filepath=str(FOLDER / "grenade.glb"), export_format="GLB", use_selection=True, export_tangents=True
)
