# Builds the placeholder magazine, assets/dev/magazine.glb: a box lying on its
# side round the origin, which is where its physics body is. Run with
#   blender --background --factory-startup --python assets/dev/magazine.py

from pathlib import Path

import bpy

FOLDER = Path(__file__).parent

# Name, base colour, metallic, roughness, then centre and full size of each
# block in Blender axes, metres; its length is along what is +Z in the game.
# The sizes match the body in modules/playground/bodies.zon.
BLOCKS = (
    ("steel", (0.05, 0.05, 0.055, 1), 0.6, 0.45, (0, 0, 0), (0.06, 0.2, 0.03)),
    ("brass", (0.7, 0.45, 0.15, 1), 1, 0.3, (0, -0.104, 0), (0.03, 0.012, 0.012)),
)

bpy.ops.wm.read_factory_settings(use_empty=True)
for name, colour, metallic, roughness, centre, size in BLOCKS:
    material = bpy.data.materials.new(name)
    material.use_nodes = True
    material.use_backface_culling = True
    shader = material.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = colour
    shader.inputs["Metallic"].default_value = metallic
    shader.inputs["Roughness"].default_value = roughness
    bpy.ops.mesh.primitive_cube_add(size=1, location=centre)
    bpy.context.object.scale = size
    bpy.context.object.data.materials.append(material)
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.transform_apply(location=True, scale=True)
bpy.ops.object.join()
bpy.ops.export_scene.gltf(
    filepath=str(FOLDER / "magazine.glb"), export_format="GLB", use_selection=True, export_tangents=True
)
