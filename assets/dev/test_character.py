# Builds assets/dev/test_character.glb: a box figure with a five-bone rig and
# `idle` and `run` clips, just enough to check skinning and blending. Run with
#   blender --background --factory-startup --python assets/dev/test_character.py
# Faces +Z in glTF; each box follows one bone.

import math
from pathlib import Path

import bpy

OUTPUT = Path(__file__).with_suffix(".glb")

# name, centre (x, y, z in Blender: Z up, figure faces -Y), half size, bone
BOXES = [
    ("torso", (0, 0, 1.15), (0.2, 0.12, 0.3), "body"),
    ("head", (0, 0, 1.6), (0.13, 0.13, 0.13), "body"),
    ("nose", (0, -0.16, 1.6), (0.03, 0.04, 0.03), "body"),
    ("leg_l", (0.1, 0, 0.42), (0.08, 0.09, 0.42), "leg_l"),
    ("leg_r", (-0.1, 0, 0.42), (0.08, 0.09, 0.42), "leg_r"),
    ("arm_l", (0.28, 0, 1.12), (0.06, 0.07, 0.33), "arm_l"),
    ("arm_r", (-0.28, 0, 1.12), (0.06, 0.07, 0.33), "arm_r"),
]

# name, head, tail, parent
BONES = [
    ("body", (0, 0, 0.85), (0, 0, 1.75), None),
    ("leg_l", (0.1, 0, 0.84), (0.1, 0, 0), "body"),
    ("leg_r", (-0.1, 0, 0.84), (-0.1, 0, 0), "body"),
    ("arm_l", (0.28, 0, 1.45), (0.28, 0, 0.8), "body"),
    ("arm_r", (-0.28, 0, 1.45), (-0.28, 0, 0.8), "body"),
]

FPS = 24
IDLE_FRAMES = 48
RUN_FRAMES = 16


def add_rig():
    data = bpy.data.armatures.new("rig")
    rig = bpy.data.objects.new("rig", data)
    bpy.context.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")
    for name, head, tail, parent in BONES:
        bone = data.edit_bones.new(name)
        bone.head = head
        bone.tail = tail
        if parent:
            bone.parent = data.edit_bones[parent]
    bpy.ops.object.mode_set(mode="OBJECT")
    return rig


def add_mesh(rig):
    vertices = []
    faces = []
    bones = []
    for _, centre, half, bone in BOXES:
        first = len(vertices)
        for x in (-1, 1):
            for y in (-1, 1):
                for z in (-1, 1):
                    vertices.append((centre[0] + x * half[0], centre[1] + y * half[1], centre[2] + z * half[2]))
                    bones.append(bone)
        for face in ((0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)):
            faces.append([first + i for i in face])
    data = bpy.data.meshes.new("figure")
    data.from_pydata(vertices, [], faces)
    data.update()
    figure = bpy.data.objects.new("figure", data)
    bpy.context.collection.objects.link(figure)
    for name, *_ in BONES:
        figure.vertex_groups.new(name=name)
    for i, bone in enumerate(bones):
        figure.vertex_groups[bone].add([i], 1.0, "REPLACE")
    figure.parent = rig
    figure.modifiers.new("rig", "ARMATURE").object = rig


def key_rotation(rig, bone_name, frame, degrees):
    bone = rig.pose.bones[bone_name]
    bone.rotation_mode = "XYZ"
    bone.rotation_euler = (math.radians(degrees), 0, 0)
    bone.keyframe_insert("rotation_euler", frame=frame)


def add_clip(rig, name, frames, swings):
    """swings maps a bone to (degrees, phase in turns); keys one sine cycle."""
    rig.animation_data_create()
    action = bpy.data.actions.new(name)
    action.use_fake_user = True
    rig.animation_data.action = action
    steps = 8
    for step in range(steps + 1):
        frame = 1 + frames * step / steps
        for bone, (degrees, phase) in swings.items():
            key_rotation(rig, bone, frame, degrees * math.sin((step / steps + phase) * math.tau))


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.context.scene.render.fps = FPS
    rig = add_rig()
    add_mesh(rig)
    add_clip(rig, "idle", IDLE_FRAMES, {"arm_l": (4, 0), "arm_r": (4, 0.5)})
    add_clip(rig, "run", RUN_FRAMES, {
        "leg_l": (40, 0),
        "leg_r": (40, 0.5),
        "arm_l": (45, 0.5),
        "arm_r": (45, 0),
    })
    rig.animation_data.action = None
    bpy.ops.export_scene.gltf(filepath=str(OUTPUT), export_format="GLB", export_animation_mode="ACTIONS")


main()
