# Builds assets/dev/view_gun.glb: the placeholder gun held in first person,
# blocks pointing along -Y in Blender, which is +Z in the game. Run with
#   blender --background --factory-startup --python assets/dev/view_gun.py

from pathlib import Path

import bpy

OUTPUT = Path(__file__).with_suffix(".glb")

# Centre and full size of each block, in Blender axes, metres.
BLOCKS = (
    ((0, -0.06, 0), (0.035, 0.26, 0.06)),
    ((0, -0.31, 0.012), (0.018, 0.26, 0.018)),
    ((0, 0.04, -0.075), (0.03, 0.05, 0.1)),
    ((0, -0.08, -0.06), (0.025, 0.05, 0.09)),
    ((0, 0.13, -0.005), (0.03, 0.12, 0.05)),
)

bpy.ops.wm.read_factory_settings(use_empty=True)
material = bpy.data.materials.new("gun")
material.use_nodes = True
shader = material.node_tree.nodes["Principled BSDF"]
shader.inputs["Base Color"].default_value = (0.05, 0.05, 0.06, 1)
shader.inputs["Metallic"].default_value = 0.6
shader.inputs["Roughness"].default_value = 0.45
for centre, size in BLOCKS:
    bpy.ops.mesh.primitive_cube_add(size=1, location=centre)
    block = bpy.context.object
    block.scale = size
    block.data.materials.append(material)
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.transform_apply(scale=True)
bpy.ops.object.join()
bpy.ops.export_scene.gltf(filepath=str(OUTPUT), export_format="GLB", use_selection=True, export_tangents=True)
