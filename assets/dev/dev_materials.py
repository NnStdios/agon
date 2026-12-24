# Principled BSDF materials with images made in code, for the test models'
# Blender scripts: the setups Blender's glTF export understands.

import math

import bpy
import numpy


def make_image(name, size, pixel, data=False, alpha=False):
    """pixel maps (u, v), each 0..1 with v up the image, to (r, g, b, a)."""
    image = bpy.data.images.new(name, size, size, alpha=alpha)
    if data:
        image.colorspace_settings.name = "Non-Color"
    pixels = []
    for y in range(size):
        for x in range(size):
            pixels.extend(pixel((x + 0.5) / size, (y + 0.5) / size))
    image.pixels.foreach_set(pixels)
    image.file_format = "PNG"
    image.pack()
    return image


def array_image(name, rows, data=False):
    """`rows`: an array of shape (size, size, 3), the bottom row first, 0..1."""
    size = rows.shape[0]
    image = bpy.data.images.new(name, size, size)
    if data:
        image.colorspace_settings.name = "Non-Color"
    pixels = numpy.ones((size, size, 4), dtype=numpy.float32)
    pixels[:, :, :3] = numpy.clip(rows, 0, 1)
    image.pixels.foreach_set(pixels.ravel())
    image.file_format = "PNG"
    image.pack()
    return image


def noise(size, seed, falloff, low=1, high=None):
    """An array of tiling noise, of mean 0 and deviation 1. Its waves, `low` to `high` across it, fade by `falloff`."""
    waves = numpy.fft.fft2(numpy.random.default_rng(seed).standard_normal((size, size)))
    each = numpy.fft.fftfreq(size, 1 / size)
    across = numpy.hypot(each[:, None], each[None, :])
    keep = (across >= low) & (across <= (high or size / 2))
    waves *= numpy.where(keep, 1 / numpy.maximum(across, 1) ** falloff, 0)
    result = numpy.fft.ifft2(waves).real
    return result / result.std()


def normals_of(height, metres):
    """Normal map values of `height`, an array in metres that tiles every `metres`."""
    step = metres / height.shape[0]
    slope_u = (numpy.roll(height, -1, 1) - numpy.roll(height, 1, 1)) / (2 * step)
    slope_v = (numpy.roll(height, -1, 0) - numpy.roll(height, 1, 0)) / (2 * step)
    normal = numpy.stack((-slope_u, -slope_v, numpy.ones_like(height)), axis=2)
    return normal / numpy.linalg.norm(normal, axis=2, keepdims=True) * 0.5 + 0.5


def height_to_normal(height, size, strength):
    """A normal map pixel function from height, a function of (u, v)."""
    step = 1 / size

    def pixel(u, v):
        slope_u = (height(u + step, v) - height(u - step, v)) * strength
        slope_v = (height(u, v + step) - height(u, v - step)) * strength
        length = math.sqrt(slope_u * slope_u + slope_v * slope_v + 1)
        return (-slope_u / length * 0.5 + 0.5, -slope_v / length * 0.5 + 0.5, 0.5 / length + 0.5, 1)

    return pixel


def _image_node(tree, image):
    node = tree.nodes.new("ShaderNodeTexImage")
    node.image = image
    return node


def make_material(name, base=None, normal=None, metallic_roughness=None, emission=None,
                  color=(1, 1, 1, 1), metallic=0.0, roughness=0.5, emission_strength=1.0, mask=False):
    """Images are optional; metallic_roughness holds roughness in G, metalness in B."""
    material = bpy.data.materials.new(name)
    material.use_nodes = True
    # Off by default, which glTF exports as double-sided.
    material.use_backface_culling = True
    tree = material.node_tree
    bsdf = next(node for node in tree.nodes if node.type == "BSDF_PRINCIPLED")
    links = tree.links
    bsdf.inputs["Base Color"].default_value = color
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    if base:
        node = _image_node(tree, base)
        links.new(node.outputs["Color"], bsdf.inputs["Base Color"])
        if mask:
            cutoff = tree.nodes.new("ShaderNodeMath")
            cutoff.operation = "GREATER_THAN"
            cutoff.inputs[1].default_value = 0.5
            links.new(node.outputs["Alpha"], cutoff.inputs[0])
            links.new(cutoff.outputs[0], bsdf.inputs["Alpha"])
    if normal:
        node = _image_node(tree, normal)
        map_node = tree.nodes.new("ShaderNodeNormalMap")
        links.new(node.outputs["Color"], map_node.inputs["Color"])
        links.new(map_node.outputs["Normal"], bsdf.inputs["Normal"])
    if metallic_roughness:
        node = _image_node(tree, metallic_roughness)
        split = tree.nodes.new("ShaderNodeSeparateColor")
        links.new(node.outputs["Color"], split.inputs["Color"])
        links.new(split.outputs["Green"], bsdf.inputs["Roughness"])
        links.new(split.outputs["Blue"], bsdf.inputs["Metallic"])
    if emission:
        node = _image_node(tree, emission)
        links.new(node.outputs["Color"], bsdf.inputs["Emission Color"])
        bsdf.inputs["Emission Strength"].default_value = emission_strength
    return material
