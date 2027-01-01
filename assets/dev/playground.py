# Builds the playground, the map the game starts on: a street of booths, each
# showing one feature of the engine beside a panel that changes it, and a yard
# for trying out movement at its end. Writes maps/playground.blend and
# maps/playground.glb. Run with
#   blender --background --factory-startup --python assets/dev/playground.py
# The models in the booths are playground_models.py's.
#
# To add a booth, write a function like those below that takes a `Booth`, and
# list it in BOOTHS. Everything in one is placed as a visitor sees it from the
# street: X to the right, Y into the booth, Z up, from the middle of its front.

import math
import sys
from pathlib import Path

import bpy
import numpy
from mathutils import Matrix, Vector

HERE = Path(__file__).parent
MAPS = HERE.parent.parent / "maps"
sys.path.insert(0, str(HERE))
sys.dont_write_bytecode = True
import playground_models as models
import test_relief
from dev_materials import array_image, make_image, make_material, noise, normals_of

STREET_HALF_WIDTH = 6
# Booths stand this far apart, walls included.
BOOTH_PITCH = 10
WALL = 0.4
WALL_HEIGHT = 3.6
# Game Z of the first booth's middle; the origin is in the middle of the street.
# modules/playground/scripts/booths.lua has these too.
FIRST_BOOTH = -30
STREET_START = -48
STREET_END = 35
YARD_END = 86
# Behind the yard, the snow field.
FIELD_END = 126
# The wall round everything, X.
EDGE = 24
EDGE_HEIGHT = 4.2

LAMP_WHITE = (1, 0.93, 0.83)
FLAT = (-math.pi / 2, 0, 0)


class Materials:
    """The map's own surfaces, each with how it sounds."""

    def __init__(self):
        tile = make_image("tile", 256, _tile)
        plaster, plaster_bumps = _plaster()
        blocks, block_bumps = _blocks()
        checks = make_image("checks", 64, lambda u, v: (0.9, 0.9, 0.86, 1) if (int(u * 2) + int(v * 2)) % 2 else (0.12, 0.13, 0.16, 1))
        stripes = make_image("stripes", 64, lambda u, v: (0.95, 0.75, 0.1, 1) if int((u + v) * 4) % 2 else (0.08, 0.08, 0.08, 1))
        planks = make_image("planks", 256, _planks)
        fence = make_image("fence", 128, _fence, alpha=True)
        self.street = self.make("Street", "concrete", base=tile, color=(0.3, 0.31, 0.34, 1), roughness=0.9)
        self.floor = self.make("Floor", "concrete", base=tile, color=(0.62, 0.61, 0.58, 1), roughness=0.8)
        self.dark_floor = self.make("DarkFloor", "concrete", base=tile, color=(0.14, 0.15, 0.18, 1), roughness=0.8)
        self.concrete = self.make("Concrete", "concrete", base=tile, color=(0.5, 0.5, 0.5, 1), roughness=0.9)
        self.grass = self.make("Grass", "gravel", color=(0.16, 0.24, 0.1, 1), roughness=0.95)
        self.wall = self.make("Wall", "plaster", base=plaster, normal=plaster_bumps, color=(0.7, 0.68, 0.64, 1), roughness=0.9)
        self.dark_wall = self.make("DarkWall", "plaster", base=plaster, normal=plaster_bumps, color=(0.06, 0.065, 0.08, 1), roughness=0.9)
        self.edge = self.make("Edge", "brick", base=blocks, normal=block_bumps, color=(0.35, 0.36, 0.38, 1), roughness=0.9)
        self.carpet = self.make("Carpet", "carpet", color=(0.35, 0.07, 0.08, 1), roughness=0.95)
        self.wood = self.make("Wood", "wood", base=planks, roughness=0.7)
        self.metal = self.make("Metal", "metal", color=(0.6, 0.62, 0.65, 1), metallic=1, roughness=0.35)
        self.brass = self.make("Brass", "metal", color=(0.9, 0.62, 0.25, 1), metallic=1, roughness=0.2)
        self.leaves = self.make("Leaves", "none", color=(0.07, 0.2, 0.09, 1), roughness=0.95)
        self.checks = self.make("Checks", "plaster", base=checks, roughness=0.8)
        self.stripes = self.make("Stripes", "metal", base=stripes, roughness=0.6)
        self.fence = self.make("Fence", "none", base=fence, mask=True, roughness=0.6)
        self.board = self.make("Board", "wood", color=(0.03, 0.032, 0.04, 1), roughness=0.6)
        self.ink = self.make("Ink", "none", color=(0.03, 0.03, 0.04, 1), roughness=0.95)
        self.on_walls = {self.wall, self.dark_wall, self.edge}
        self.made = {}
        # Shines a little, to be read in the shade too.
        self.sign = self.glow((0.9, 0.9, 0.9), 0.8)
        # Signs are to be read in any weather.
        for material in (self.board, self.ink, self.sign):
            material["no_overlays"] = True

    @staticmethod
    def make(name, substance, **looks):
        material = make_material(name, **looks)
        material["substance"] = substance
        if "base" in looks and "color" in looks:
            _tint(material, looks["color"])
        return material

    def paint(self, color, roughness=0.6, metallic=0.0):
        """A plain colour; the same one again is the same material."""
        key = ("Paint", *color, roughness, metallic)
        if key not in self.made:
            sounds = "metal" if metallic else "plaster"
            self.made[key] = self.make(_name(key), sounds, color=(*color, 1), roughness=roughness, metallic=metallic)
        return self.made[key]

    def stained(self, color):
        """Clear glass of a colour."""
        key = ("Stained", *color)
        if key not in self.made:
            material = self.make(_name(key), "glass", color=(*color, 1), roughness=0.05)
            _shader(material).inputs["Transmission Weight"].default_value = 1
            self.made[key] = material
        return self.made[key]

    def glow(self, color, strength):
        """Shines `strength` times as bright as white paper in full light, and lights nothing."""
        key = ("Glow", *color, strength)
        if key not in self.made:
            material = self.make(_name(key), "none", color=(0, 0, 0, 1))
            shader = _shader(material)
            shader.inputs["Emission Color"].default_value = (*color, 1)
            shader.inputs["Emission Strength"].default_value = strength
            self.made[key] = material
        return self.made[key]


def _name(key):
    return "_".join(f"{part:g}" if not isinstance(part, str) else part for part in key)


def _shader(material):
    return next(node for node in material.node_tree.nodes if node.type == "BSDF_PRINCIPLED")


def _tile(u, v):
    """A square metre of concrete with a joint round it."""
    if min(u, 1 - u, v, 1 - v) < 0.015:
        return (0.55, 0.55, 0.55, 1)
    turn = 2 * math.pi
    grain = math.sin(turn * (6 * u + 0.5 * math.sin(turn * 3 * v))) * math.sin(turn * (5 * v + 0.4 * math.sin(turn * 2 * u)))
    shade = 0.96 + 0.04 * grain
    return (shade, shade, shade, 1)


# A texture of a wall is this wide, m.
WALL_TEXTURE = 2.0
WALL_TEXTURE_SIZE = 1024


def _plaster():
    """Colour and normals of rough plaster."""
    size = WALL_TEXTURE_SIZE
    grain = noise(size, 1, 0.6, low=60)
    trowel = noise(size, 2, 1.6, low=3, high=80)
    stains = noise(size, 3, 1.8, low=1, high=24)
    pits = numpy.clip(noise(size, 4, 0.8, low=24, high=200) - 2.2, 0, 1)
    shade = 0.93 + 0.018 * grain + 0.012 * trowel + 0.018 * stains - 0.25 * pits
    height = 0.00012 * grain + 0.0007 * trowel - 0.0015 * pits
    return _wall_images("plaster", shade, height)


def _blocks():
    """Colour and normals of blocks, 0.5 by 0.25 m, laid in courses."""
    size = WALL_TEXTURE_SIZE
    along, up = numpy.meshgrid((numpy.arange(size) + 0.5) / size * WALL_TEXTURE, (numpy.arange(size) + 0.5) / size * WALL_TEXTURE)
    course = (up / 0.25).astype(int)
    shifted = along / 0.5 + 0.5 * (course % 2)
    block = shifted.astype(int) % 4
    to_side = numpy.minimum(shifted % 1, 1 - shifted % 1) * 0.5
    to_edge = numpy.minimum(up % 0.25, 0.25 - up % 0.25)
    face = numpy.clip((numpy.minimum(to_side, to_edge) - 0.004) / 0.005, 0, 1)
    tone = numpy.random.default_rng(5).uniform(-0.06, 0.06, (8, 4))[course % 8, block]
    grain = noise(size, 6, 0.5, low=50)
    pits = numpy.clip(noise(size, 7, 0.7, low=40, high=300) - 1.8, 0, 1)
    shade = (0.9 + tone + 0.025 * grain - 0.3 * pits) * (0.62 + 0.38 * face)
    height = 0.004 * face + 0.00018 * grain - 0.002 * pits
    return _wall_images("blocks", shade, height)


def _wall_images(name, shade, height):
    color = array_image(name, numpy.repeat(shade[:, :, None], 3, axis=2))
    return color, array_image(f"{name}_normal", normals_of(height, WALL_TEXTURE), data=True)


def _planks(u, v):
    plank = int(v * 5)
    across = v * 5 - plank
    joint = min(across, 1 - across) < 0.03
    wave = 0.3 * math.sin(2 * math.pi * (u + 0.37 * plank))
    grain = 0.9 + 0.1 * math.sin(2 * math.pi * (3 * across + wave))
    shade = (0.45 if joint else 1) * grain * (0.85 + 0.06 * ((plank * 7) % 5))
    return (0.72 * shade, 0.52 * shade, 0.34 * shade, 1)


def _fence(u, v):
    """Crossed wires with holes between."""
    along, across = (u + v) * 8 % 1, (u - v) * 8 % 1
    wire = min(along, 1 - along) < 0.12 or min(across, 1 - across) < 0.12
    return (0.55, 0.57, 0.6, 1 if wire else 0)


def _tint(material, color):
    """Multiplies the material's image by `color`, in the way glTF can say."""
    tree = material.node_tree
    base = _shader(material).inputs["Base Color"]
    image = base.links[0].from_socket
    mix = tree.nodes.new("ShaderNodeMix")
    mix.data_type = "RGBA"
    mix.blend_type = "MULTIPLY"
    inputs = [socket for socket in mix.inputs if socket.type == "RGBA"]
    mix.inputs[0].default_value = 1
    tree.links.new(image, inputs[0])
    inputs[1].default_value = color
    tree.links.new(next(socket for socket in mix.outputs if socket.type == "RGBA"), base)


def _turned(turn):
    x, y, z = turn
    return Matrix.Rotation(z, 4, "Z") @ Matrix.Rotation(y, 4, "Y") @ Matrix.Rotation(x, 4, "X")


# How far letters stand out: on the ground in m, on walls as a share of their size.
LETTERS_ON_GROUND = 0.25
LETTERS_ON_WALLS = 0.04


class Place:
    """Somewhere to put things, by its own axes."""

    def __init__(self, name, matrix, materials):
        self.name = name
        self.matrix = matrix
        self.materials = materials

    def direction(self, x, y, z):
        """A direction here as the map's, for a mover's `move`."""
        return list(self.matrix.to_3x3() @ Vector((x, y, z)))

    def add(self, name, data, location, turn=(0, 0, 0), **properties):
        """An object at `location`, turned by `turn` radians; `properties` are its custom ones."""
        made = bpy.data.objects.new(f"{self.name}_{name}", data)
        made.matrix_world = self.matrix @ Matrix.Translation(location) @ _turned(turn)
        for key, value in properties.items():
            made[key] = value
        bpy.context.scene.collection.objects.link(made)
        return made

    def solid(self, name, vertices, faces, material, location=(0, 0, 0), turn=(0, 0, 0), **properties):
        """A mesh whose texture is laid on it in metres."""
        data = bpy.data.meshes.new(f"{self.name}_{name}")
        data.from_pydata(vertices, [], faces)
        data.update()
        uv = data.uv_layers.new(name="UVMap")
        offset = Vector(location)
        metres = WALL_TEXTURE if material in self.materials.on_walls else 1
        for polygon in data.polygons:
            axis = max(range(3), key=lambda i: abs(polygon.normal[i]))
            right, up = ((1, 2), (0, 2), (0, 1))[axis]
            for loop in polygon.loop_indices:
                point = data.vertices[data.loops[loop].vertex_index].co + offset
                uv.data[loop].uv = (point[right] / metres, point[up] / metres)
        data.materials.append(material)
        return self.add(name, data, location, turn, **properties)

    def box(self, name, low, high, material, turn=0, pivot=None, **properties):
        """An upright box from corner to corner, turned about its middle, or about `pivot`."""
        low, high = Vector(low), Vector(high)
        origin = Vector(pivot) if pivot else (low + high) / 2
        low, high = low - origin, high - origin
        corners = [(x, y, z) for x in (low.x, high.x) for y in (low.y, high.y) for z in (low.z, high.z)]
        faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        return self.solid(name, corners, faces, material, origin, (0, 0, turn), **properties)

    def prism(self, name, section, y, material):
        """`section`, a list of (x, z) going counter-clockwise as seen from the front, drawn out over `y` (a range)."""
        count = len(section)
        corners = [(x, depth, z) for depth in y for x, z in section]
        faces = [tuple(range(count)), tuple(reversed(range(count, 2 * count)))]
        faces += [(i, i + count, (i + 1) % count + count, (i + 1) % count) for i in range(count)]
        return self.solid(name, corners, faces, material)

    def ramp(self, name, x, y, height, material):
        """Over `x` and `y` (ranges), rising to `height` along Y."""
        corners = [(x[0], y[0], 0), (x[1], y[0], 0), (x[0], y[1], 0), (x[1], y[1], 0), (x[0], y[1], height), (x[1], y[1], height)]
        faces = [(0, 1, 5, 4), (0, 2, 3, 1), (2, 4, 5, 3), (0, 4, 2), (1, 3, 5)]
        return self.solid(name, corners, faces, material)

    def cylinder(self, name, center, radius, height, material, top_radius=None, sides=24, **properties):
        """Standing on `center`; a stump of a cone with another `top_radius`."""
        top_radius = radius if top_radius is None else top_radius
        ring = [(math.cos(2 * math.pi * i / sides), math.sin(2 * math.pi * i / sides)) for i in range(sides)]
        vertices = [(radius * x, radius * y, 0) for x, y in ring] + [(top_radius * x, top_radius * y, height) for x, y in ring]
        faces = [(i, (i + 1) % sides, sides + (i + 1) % sides, sides + i) for i in range(sides)]
        faces += [tuple(reversed(range(sides))), tuple(range(sides, 2 * sides))]
        made = self.solid(name, vertices, faces, material, center, **properties)
        for polygon in made.data.polygons:
            polygon.use_smooth = len(polygon.vertices) == 4
        # Its caps keep a hard edge.
        made.data.set_sharp_from_angle(angle=math.radians(60))
        return made

    def ball(self, name, center, radius, material, **properties):
        bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=16, radius=radius, calc_uvs=True)
        bpy.ops.object.shade_smooth()
        made = bpy.context.object
        data = made.data
        bpy.data.objects.remove(made)
        data.materials.append(material)
        return self.add(name, data, center, **properties)

    def text(self, body, location, size, material, turn=(0, 0, 0), align="CENTER"):
        """Flat letters facing the visitor, their middle at `location`; `turn=FLAT` lays them on the ground."""
        curve = bpy.data.curves.new("text", "FONT")
        curve.body = body
        curve.size = size
        curve.resolution_u = 2
        # Out of the snow, on the ground as deep as it gets by itself.
        curve.extrude = LETTERS_ON_GROUND if turn == FLAT else LETTERS_ON_WALLS * size
        curve.align_x = align
        curve.align_y = "CENTER"
        holder = bpy.data.objects.new("text", curve)
        bpy.context.scene.collection.objects.link(holder)
        data = bpy.data.meshes.new_from_object(holder.evaluated_get(bpy.context.evaluated_depsgraph_get()))
        bpy.data.objects.remove(holder)
        bpy.data.curves.remove(curve)
        data.materials.clear()
        data.materials.append(material)
        x, y, z = turn
        return self.add("Text", data, location, (x + math.pi / 2, y, z), no_collision=True)

    def plaque(self, body, location, size):
        """Bright letters on a dark plate against a wall, whose front is at `location`."""
        x, y, z = location
        half = 0.32 * size * len(body) + 0.3 * size
        self.box("Plaque", (x - half, y - 0.03, z - 0.8 * size), (x + half, y, z + 0.8 * size), self.materials.board, no_collision=True)
        self.text(body, (x, y - 0.036, z), size, self.materials.sign)

    def entity(self, name, kind, location, turn=0, **properties):
        """An Empty the game reads; it faces the visitor."""
        return self.add(name, None, location, (0, 0, turn), **{"class": kind, **properties})

    def model(self, name, file, location, turn=0, clips=None):
        """A model of assets/dev, not solid; two `clips` blend back and forth."""
        properties = {"model": f"/assets/dev/{file}.oum"}
        if clips:
            properties["clips"] = clips
        return self.entity(name, "model", location, turn, **properties)

    def lamp(self, name, location, watts, color=LAMP_WHITE, reach=None, dynamic=False, aim=None, cone=90):
        """A bare light. A `dynamic` one is drawn live, as far as `reach`; `aim` points a spot at a place."""
        data = bpy.data.lights.new(f"{self.name}_{name}", "SPOT" if aim else "POINT")
        data.energy = watts
        data.color = color
        if reach:
            data.use_custom_distance = True
            data.cutoff_distance = reach
        made = self.add(name, data, location, **({"dynamic": True} if dynamic else {}))
        if aim:
            data.spot_size = math.radians(cone)
            toward = (Vector(aim) - Vector(location)).to_track_quat("-Z", "Y").to_matrix().to_4x4()
            made.matrix_world = self.matrix @ Matrix.Translation(location) @ toward
        return made

    def ceiling_lamp(self, name, x, y, z, watts, color=LAMP_WHITE):
        """A baked lamp under a glowing plate."""
        self.box(f"{name}Plate", (x - 0.5, y - 0.12, z - 0.06), (x + 0.5, y + 0.12, z), self.materials.glow(color, 2), no_collision=True)
        self.lamp(name, (x, y, z - 0.35), watts, color)

    def night_lamp(self, x, y, z, watts):
        """A baked lamp out in the open, to see by at night, on an arm from half a metre behind it."""
        self.box("LampArm", (x - 0.03, y, z + 0.1), (x + 0.03, y + 0.5, z + 0.16), self.materials.metal, no_collision=True)
        self.ball("NightBulb", (x, y, z), 0.12, self.materials.glow(LAMP_WHITE, 3), no_collision=True)
        # Under the bulb, which would shade it all round.
        self.lamp("NightLamp", (x, y, z - 0.2), watts)

    def reflected_room(self, low, high):
        """The box whose walls shiny things in it mirror, as seen from its middle."""
        # The booth's walls are the box's, so only its open side needs to blend: into the walls, or their feet show it.
        blend = 0.05
        low, high = Vector(low) - Vector((blend,) * 3), Vector(high) + Vector((blend,) * 3)
        probe = self.entity("Probe", "reflection_probe", (low + high) / 2)
        probe.empty_display_type = "CUBE"
        probe.empty_display_size = 1
        probe["blend_distance"] = blend
        probe.matrix_world = probe.matrix_world @ Matrix.Diagonal((*((high - low) / 2), 1))

    def panel(self, title, text, location, turn=0, cvars=(), presets=()):
        """A board with a sign on it; `location` is the ground under its middle.
        `presets` are (label, "cvar value; cvar value") pairs, a button each."""
        width = 2.4
        lines = sum(1 + len(line) // 60 for line in text.split("\n"))
        # As many buttons to a row as `presets_per_row` in src/client/WorldPanels.zig.
        rows = len(cvars) + math.ceil(len(presets) / 3)
        height = 0.3 + 0.07 * lines + 0.127 * rows
        low = 1.0 if height < 1.1 else 0.55
        board = Place(f"{self.name}Panel", self.matrix @ Matrix.Translation(location) @ _turned((0, 0, turn)), self.materials)
        half = width / 2 + 0.05
        board.box("Board", (-half, 0, low - 0.05), (half, 0.06, low + height + 0.05), self.materials.board)
        for x in (-half + 0.2, half - 0.2):
            board.box("Leg", (x - 0.04, 0.06, 0), (x + 0.04, 0.12, low + height), self.materials.metal)
        properties = {"title": title, "text": text, "size": [width, height]}
        if cvars:
            properties["cvars"] = " ".join(cvars)
        if presets:
            properties["presets"] = " | ".join(f"{label}: {settings}" for label, settings in presets)
        board.entity("Sign", "panel", (0, -0.02, low + height / 2), **properties)


# What a panel offers for the light the player carries, and buttons for it.
CARRIED_LIGHT = ["render_debug_light", "render_debug_light_shape", "render_debug_light_strength", "render_debug_light_cone_degrees"]
CARRIED_LIGHT_PRESETS = [
    ("Torch", "render_debug_light true; render_debug_light_shape 1; render_debug_light_strength 20; render_debug_light_cone_degrees 30"),
    ("Pinpoint", "render_debug_light true; render_debug_light_shape 1; render_debug_light_strength 5; render_debug_light_cone_degrees 6"),
    ("Lamp", "render_debug_light true; render_debug_light_shape 0; render_debug_light_strength 5"),
    ("Off", "render_debug_light false"),
]


class Booth(Place):
    """One of the street's booths: floor, walls, and a named beam over its front."""

    def __init__(self, name, title, side, slot, accent, materials, slots=1, depth=8.0, floor=None, wall=None, roof=False, back=WALL_HEIGHT):
        middle = FIRST_BOOTH + BOOTH_PITCH * (slot + (slots - 1) / 2)
        # Blender's X and Y are the game's X and Z turned half round.
        sign = 1 if side == "left" else -1
        super().__init__(name, Matrix.Translation((sign * STREET_HALF_WIDTH, -middle, 0)) @ Matrix.Rotation(-sign * math.pi / 2, 4, "Z"), materials)
        self.half = BOOTH_PITCH * slots / 2 - WALL / 2
        self.depth = depth
        half, wall = self.half, wall or materials.wall
        self.box("Floor", (-half - WALL / 2, 0, -0.5), (half + WALL / 2, depth + WALL, 0), floor or materials.floor)
        # Neighbours share a wall, built by the one nearer the start of the street.
        far_wall, near_wall = (half, -half - WALL)[::sign]
        for x in (far_wall, near_wall) if slot == 0 else (far_wall,):
            self.box("Side", (x, 0, 0), (x + WALL, depth + WALL, WALL_HEIGHT), wall)
        self.night_lamp(far_wall + 0.2, -0.5, 3.3, 60)
        self.box("Back", (-half, depth, 0), (half, depth + WALL, back), wall)
        if roof:
            self.box("Roof", (-half, WALL, WALL_HEIGHT - 0.2), (half, depth, WALL_HEIGHT), wall)
        self.box("Beam", (-half, 0, WALL_HEIGHT - 0.7), (half, WALL, WALL_HEIGHT), materials.board)
        self.box("Stripe", (-half, 0, WALL_HEIGHT - 0.78), (half, WALL, WALL_HEIGHT - 0.7), materials.glow(accent, 1.5), no_collision=True)
        self.text(title, (-half + 0.35, -0.012, WALL_HEIGHT - 0.36), 0.5, materials.sign, align="LEFT")

    def controls(self, title, text, cvars=(), presets=(), y=0.6):
        """The booth's panel, to the right of what it shows and turned toward the middle."""
        self.panel(title, text, (self.half - 1.35, y, 0), -0.35, cvars, presets)

    def stand(self, x, y, height, size=0.6, label=None):
        """A block to show something on, with its name on the front."""
        self.box("Stand", (x - size / 2, y - size / 2, 0), (x + size / 2, y + size / 2, height), self.materials.wall)
        if label:
            self.text(label, (x, y - size / 2 - 0.006, height - 0.12), 0.13, self.materials.ink)

    def keep_out(self, low, high):
        """Unseen and solid, for models, which are not solid."""
        self.box("KeepOut", low, high, self.materials.wall, no_render=True)


def sky(booth):
    paint = booth.materials
    for x, height in ((-4, 1.2), (-3.1, 2), (-2.2, 2.8)):
        booth.cylinder("Column", (x, 6.3, 0), 0.24, height, paint.concrete)
        booth.box("Cap", (x - 0.35, 5.95, height), (x + 0.35, 6.65, height + 0.15), paint.wood)
    # A roof of slats on four posts.
    for x in (-1, 2.2):
        for y in (4.2, 7):
            booth.box("Post", (x - 0.08, y - 0.08, 0), (x + 0.08, y + 0.08, 2.5), paint.wood)
        booth.box("Rail", (x - 0.06, 3.9, 2.5), (x + 0.06, 7.3, 2.62), paint.wood)
    for i in range(12):
        y = 4 + i * 0.28
        booth.box("Slat", (-1.3, y, 2.62), (2.5, y + 0.09, 2.74), paint.wood)
    booth.ball("Ball", (0.6, 5.6, 0.45), 0.45, paint.paint((0.75, 0.3, 0.12)))
    booth.solid("Fence", [(-4.5, 3.6, 0), (-1.6, 3.6, 0), (-1.6, 3.6, 1.8), (-4.5, 3.6, 1.8)], [(0, 1, 2, 3)], paint.fence, no_collision=True)
    booth.keep_out((-4.5, 3.57, 0), (-1.6, 3.63, 1.8))
    for x in (-4.5, -3.05, -1.6):
        booth.box("FencePost", (x - 0.04, 3.61, 0), (x + 0.04, 3.69, 1.85), paint.metal)
    # A pole whose shadow turns over a white disc.
    booth.cylinder("Dial", (-3, 1.7, 0), 1.1, 0.06, paint.paint((0.8, 0.8, 0.78)), sides=48)
    booth.cylinder("DialPole", (-3, 1.7, 0.06), 0.035, 1.3, paint.paint((0.7, 0.1, 0.08)), sides=12)
    air = 'sv_sky_override true; sv_sky_image ""; sv_sky_sun true; sv_sky_sun_shadows true; sv_sky_sun_follow_image false'
    booth.controls(
        "Sky, sun and shadows",
        "The sun lights the whole map live. Move it and watch the shadows turn.\nSky images are picked in Settings, Sky.",
        [
            "sv_sky_sun_elevation_degrees",
            "sv_sky_sun_azimuth_degrees",
            "sv_sky_sun_strength",
            "sv_sky_haze",
            "sv_sky_image_brightness",
            "sv_sky_sun_shadows",
            "render_sun_shadows",
            "render_sun_shadow_filter",
            "render_sun_shadow_size",
        ],
        [
            ("Clear day", f"{air}; sv_sky_sun_elevation_degrees 50; sv_sky_sun_strength 3; sv_sky_haze 1"),
            ("Low sun", f"{air}; sv_sky_sun_elevation_degrees 8; sv_sky_sun_strength 4; sv_sky_haze 3"),
            ("Night", f"{air}; sv_sky_sun_elevation_degrees -12; sv_sky_sun_strength 3; sv_sky_haze 1"),
            ("The map's own", "sv_sky_override false"),
        ],
    )


def materials(booth):
    paint = booth.materials
    y = 4.4
    half_bank = models.STEPS * models.SPHERE_SPACING / 2
    booth.model("Spheres", "playground_materials", (0, y, 0))
    for bank, center in enumerate(models.BANK_CENTERS):
        left, right = center - half_bank, center + half_bank
        booth.box("Shelf", (left, y + 0.28, 0), (right, y + 0.36, 2.8), paint.wall)
        for index, (label, _) in enumerate(models.MATERIAL_BANKS[bank]):
            top = models.row_height(index) - models.SPHERE_RADIUS
            booth.box("Board", (left, y - 0.24, top - 0.1), (right, y + 0.28, top), paint.board)
            booth.text(label, (center, y - 0.246, top - 0.05), 0.075, paint.sign)
        booth.keep_out((left, y - 0.24, 0), (right, y + 0.28, 2.8))
    booth.ceiling_lamp("Lamp0", -3, 2, 3.4, 130)
    booth.ceiling_lamp("Lamp1", 1.5, 2, 3.4, 130)
    booth.ceiling_lamp("Lamp2", 3.4, 6, 3.4, 60)
    # Highlights come from live lights alone.
    booth.lamp("Shine", (-1.5, 1.4, 2.9), 90, dynamic=True, reach=9)
    booth.reflected_room((-booth.half, -0.4, 0), (booth.half, 8, 3.4))
    booth.controls(
        "Materials",
        "Every ball in a row differs in one thing, named under it.\nCarry a light, and the shine moves as you do.",
        ["render_reflection_probes", "render_tone_mapping", *CARRIED_LIGHT],
        CARRIED_LIGHT_PRESETS,
    )


def reflections(booth):
    paint = booth.materials
    # Strips from polished to dull, just above the booth's own floor.
    edges = [-4.8, -2.9, -1, 0.9, 2.8]
    for i, roughness in enumerate((0.03, 0.12, 0.25, 0.5)):
        booth.box("Strip", (edges[i], 0.5, 0), (edges[i + 1], 8, 0.02), paint.paint((0.05, 0.055, 0.07), roughness))
        booth.text(f"roughness {roughness:g}", ((edges[i] + edges[i + 1]) / 2, 0.75, 0.026), 0.16, paint.sign, turn=FLAT)
    booth.box("Mirror", (-4.4, 7.94, 0.25), (0.6, 8, 2.75), paint.paint((0.92, 0.93, 0.95), 0.02, 1.0))
    booth.box("BrassMirror", (0.9, 7.94, 0.25), (3, 8, 2.75), paint.paint((0.95, 0.72, 0.42), 0.18, 1.0))
    for i, color in enumerate(((0.8, 0.1, 0.08), (0.1, 0.55, 0.2), (0.1, 0.25, 0.8), (0.85, 0.6, 0.05))):
        booth.cylinder("Column", (-4.4, 2 + i * 1.3, 0), 0.2, 2.6, paint.paint(color))
    booth.ball("Chrome", (2.1, 5.6, 0.62), 0.6, paint.paint((0.95, 0.95, 0.95), 0.02, 1.0))
    # What moves, which only traced reflections show.
    booth.box("Mover", (-4, 5.2, 0.6), (-3.4, 5.8, 1.2), paint.paint((0.9, 0.3, 0.05)), **{"class": "platform", "move": booth.direction(3.6, 0, 0), "travel_seconds": 2.5, "wait_seconds": 0.5})
    booth.model("Runner", "test_character", (-2.6, 3.3, 0.02), clips="idle run")
    booth.ceiling_lamp("Lamp0", -2.5, 3, 3.4, 130)
    booth.ceiling_lamp("Lamp1", 1.5, 5, 3.4, 110)
    booth.reflected_room((-booth.half, 0.4, 0), (booth.half, 8, 3.4))
    booth.controls(
        "Reflections",
        "Shiny things mirror a picture of the room, taken as the map loads. The runner and the orange box move, so they are missing from it until rays are traced, which can show the room itself too, sharp and in its place.\nKeep the pictures on with rays: rough things and what no ray reaches need them.\nTracing takes some seconds to start the first time.",
        [
            "render_ray_traced_reflections",
            "render_ray_traced_reflections_map",
            "render_ray_traced_reflections_roughness_max",
            "render_ray_traced_reflections_bounces",
            "render_ray_traced_reflections_distance_max",
            "render_reflection_probes",
            "render_reflection_probe_bounces",
            "render_reflection_probe_size",
        ],
        [
            ("Trace all", "render_reflection_probes true; render_ray_traced_reflections true; render_ray_traced_reflections_map true"),
            ("Mixed", "render_reflection_probes true; render_ray_traced_reflections true; render_ray_traced_reflections_map false"),
            ("Pictures only", "render_reflection_probes true; render_ray_traced_reflections false"),
            ("New picture", "capture_reflection_probes"),
        ],
    )


def glass(booth):
    paint = booth.materials
    y = 4.4
    booth.model("Glass", "playground_glass", (0, y, 0))
    half = models.PANE_SIZE[0] / 2
    for index, (name, _) in enumerate(models.PANES):
        x = models.FIRST_PANE + index * models.PANE_SPACING
        booth.box("Sill", (x - half - 0.05, y - 0.1, 0), (x + half + 0.05, y + 0.1, 0.1), paint.board)
        booth.text(name, (x, y - 0.106, 0.05), 0.09, paint.sign)
        booth.keep_out((x - half, y - 0.03, 0.1), (x + half, y + 0.03, 2))
    near = y - models.GLASS_STAND_DISTANCE
    for name, x in models.GLASS_STANDS:
        booth.stand(x, near, models.GLASS_STAND_HEIGHT, label=name)
        booth.keep_out((x - 0.3, near - 0.3, models.GLASS_STAND_HEIGHT), (x + 0.3, near + 0.3, 1.5))
    # Things to look at through it.
    booth.box("Backdrop", (-4.7, 7.94, 0), (1.8, 8, 3), paint.checks)
    booth.model("Runner", "test_character", (-2.7, 6.2, 0), clips="idle run")
    for x, color in ((-4.2, (0.8, 0.1, 0.08)), (-1, (0.1, 0.5, 0.2)), (0.7, (0.1, 0.25, 0.8))):
        booth.cylinder("Column", (x, 6.6, 0), 0.16, 2.4, paint.paint(color))
    booth.ceiling_lamp("Lamp0", -3, 2.4, 3.4, 90)
    booth.ceiling_lamp("Lamp1", 0.5, 2.4, 3.4, 90)
    booth.ceiling_lamp("Lamp2", -1.3, 6.4, 3.4, 130)
    booth.lamp("Shine", (-1.5, 1.2, 2.8), 60, dynamic=True, reach=8)
    booth.reflected_room((-booth.half, -0.4, 0), (booth.half, 8, 3.4))
    booth.controls(
        "Glass",
        "Walk round it: glass bends, tints, and blurs what is behind it, other glass too.\nThe prism splits light into colours.\nTracing rays gets the block, ball, and prism right from every side.\nGlass detail saves time on glass too far off to tell. Lower its distance multiplier to see what goes.",
        [
            "render_glass_refraction",
            "render_ray_traced_glass",
            "render_glass_spectrum_samples",
            "render_transparent_layers_max",
            "render_glass_detail",
            "render_glass_detail_distance_multiplier",
        ],
    )


def skin(booth):
    paint = booth.materials
    y, height = 2.8, models.SKIN_STAND_HEIGHT
    booth.model("Shapes", "playground_skin", (0, y, 0))
    for name, pair in models.SKIN_PAIRS:
        for x, label in zip(pair, (name, "Plain")):
            booth.stand(x, y, height, size=0.55, label=label)
            booth.keep_out((x - 0.25, y - 0.25, height), (x + 0.25, y + 0.25, height + 0.6))
            # Behind, level with the ears, so that thin parts glow.
            booth.lamp(f"Behind{name}{label}", (x + 0.05, y + 0.75, height + 0.42), 14, color=(1, 0.9, 0.75), dynamic=True, reach=3)
    booth.stand(models.LEAF_X, y, height, size=0.45, label="Leaf")
    booth.lamp("BehindLeaf", (models.LEAF_X, y + 0.6, height + 0.4), 10, dynamic=True, reach=3)
    # From the side, for shade across the faces.
    booth.lamp("Side", (-2.6, 0.7, 2.6), 60, dynamic=True, reach=8)
    booth.ceiling_lamp("Lamp", -1, 1.6, 3.4, 40)
    booth.reflected_room((-booth.half, -0.4, 0), (booth.half, 8, 3.4))
    booth.controls(
        "Skin, wax and jade",
        "Light goes into these and comes out beside where it went in. Each has a plain twin on its right.\nLook at the ears: the lamps behind shine through them.",
        ["render_subsurface_blur", "render_subsurface_blur_samples", "render_subsurface_transmission", *CARRIED_LIGHT],
        CARRIED_LIGHT_PRESETS,
    )


def relief(booth):
    paint = booth.materials
    size = test_relief.SIZE
    images = {
        "base": make_image("bricks", size, test_relief.color),
        "normal": make_image("bricks_normal", size, test_relief.height_to_normal(test_relief.height, size, size / 2), data=True),
    }
    shaded = paint.make("BricksRelief", "brick", roughness=0.8, **images)
    shaded["relief_shadows"] = True
    plain = paint.make("Bricks", "brick", roughness=0.8, **images)
    for label, x, material in (("With its own shadows", -4.5, shaded), ("Without", -0.75, plain)):
        booth.box("Bricks", (x, 6, 0), (x + 3.2, 6.3, 2.6), material)
        booth.box("Header", (x, 6, 2.6), (x + 3.2, 6.3, 2.9), paint.board)
        booth.text(label, (x + 1.6, 5.988, 2.75), 0.2, paint.sign)
    # Between the walls and close to them, so that it rakes both alike.
    lamp = (-1.02, 5.65, 1.5)
    booth.lamp("Rake", lamp, 30, dynamic=True, reach=7)
    booth.ball("Bulb", lamp, 0.05, paint.glow((1, 0.9, 0.7), 4), no_collision=True)
    booth.cylinder("Pole", (lamp[0], lamp[1], 0), 0.02, lamp[2] - 0.05, paint.metal, sides=8)
    booth.ceiling_lamp("Lamp", -1, 2, 3.4, 25)
    booth.controls(
        "Relief",
        "Two flat walls with the same bumps. Only the left one lets its bricks shade the joints.\nCarry a light close along both.",
        ["render_relief_shadows", *CARRIED_LIGHT],
        CARRIED_LIGHT_PRESETS,
    )


def lights(booth):
    paint = booth.materials
    red, green = paint.paint((0.75, 0.06, 0.05), 0.9), paint.paint((0.08, 0.5, 0.12), 0.9)
    booth.box("Divider", (-1.35, 2.3, 0), (-1.15, 8, 3.4), paint.wall)
    booth.box("End", (2.3, 2.3, 0), (2.5, 8, 3.4), paint.wall)
    for label, left, dynamic in (("Baked lamp", -4.8, False), ("Live lamp", -1.15, True)):
        right = left + 3.45
        middle = (left + right) / 2
        booth.box("RedWall", (left, 2.6, 0), (left + 0.04, 8, 3.4), red)
        booth.box("GreenWall", (right - 0.04, 2.6, 0), (right, 8, 3.4), green)
        booth.box("Block", (middle - 1.2, 6.6, 0), (middle - 0.4, 7.4, 1.5), paint.wall, turn=0.35)
        booth.box("LowBlock", (middle + 0.6, 6, 0), (middle + 1.3, 6.7, 0.7), paint.wall, turn=-0.3)
        booth.lamp(label.split()[0], (middle, 3.9, 2.9), 90, dynamic=dynamic, reach=9 if dynamic else None)
        booth.box("Plate", (middle - 0.5, 3.78, 3.34), (middle + 0.5, 4.02, 3.4), paint.glow(LAMP_WHITE, 2), no_collision=True)
        booth.model("Figure", "test_character", (middle + 0.1, 5.4, 0), clips="idle")
        # A table of coloured glass, for what light through it does.
        for i, color in enumerate(((1, 0.5, 0.08), (0.12, 0.35, 1))):
            booth.box("Tabletop", (middle - 1.3 + 0.45 * i, 4.4, 0.97), (middle - 0.85 + 0.45 * i, 5, 1), paint.stained(color))
        for x, y in ((-1.28, 4.42), (-1.28, 4.95), (-0.43, 4.42), (-0.43, 4.95)):
            booth.box("TableLeg", (middle + x, y, 0), (middle + x + 0.03, y + 0.03, 0.97), paint.metal)
        booth.box("Lintel", (left, 2.3, 2.85), (right, 2.5, 3.4), paint.board)
        booth.text(label, (middle, 2.288, 3.1), 0.3, paint.sign)
    # Red by itself, green and blue half over each other.
    for name, x, color in (("Red", 3.0, (1, 0.15, 0.1)), ("Green", 3.8, (0.1, 1, 0.3)), ("Blue", 4.25, (0.2, 0.35, 1))):
        booth.lamp(f"Spot{name}", (x, 5.6, 2.6), 110, color=color, aim=(x, 8, 1.3), cone=17)
    booth.plaque("Baked spots", (3.65, 8, 2.6), 0.2)
    booth.controls(
        "Lights",
        "Baked lamps are free, with soft shadows and light that bounces off the coloured walls.\nLive ones can change. Turn their shadows off to see them shine through the walls.\nTraced, the coloured glass table colours the light under it.",
        ["render_light_shadows", "render_ray_traced_light_shadows", "render_light_shadows_max", "render_light_shadow_size", "render_light_shadow_filter", *CARRIED_LIGHT],
        CARRIED_LIGHT_PRESETS,
    )


def look(booth):
    paint = booth.materials
    for i, strength in enumerate((0.5, 1, 2, 4, 8, 16)):
        x = -4 + i * 1.05
        booth.box("Stand", (x - 0.25, 3.35, 0), (x + 0.25, 3.85, 1), paint.dark_wall)
        booth.ball("Glow", (x, 3.6, 1.24), 0.24, paint.glow((1, 0.45, 0.12), strength))
        booth.text(f"{strength:g}", (x, 3.344, 0.85), 0.16, paint.glow((0.9, 0.9, 0.9), 0.7))
    for i, color in enumerate(((1, 0.05, 0.35), (0.05, 0.7, 1), (0.3, 1, 0.15))):
        corners = [Vector((-3.4 + i * 1.9 + 0.75 * math.cos(a), 7.85, 1.9 + 0.75 * math.sin(a))) for a in (math.pi / 2 + 2 * math.pi * k / 3 for k in range(3))]
        for start, end in zip(corners, corners[1:] + corners[:1]):
            along = end - start
            tube = booth.cylinder("Neon", (0, 0, 0), 0.03, along.length, paint.glow(color, 6), sides=10, no_collision=True)
            tube.matrix_world = booth.matrix @ Matrix.Translation(start) @ along.to_track_quat("Z", "Y").to_matrix().to_4x4()
    # White paper far too close to a lamp.
    booth.box("Paper", (2.6, 6.8, 0), (4.4, 6.9, 1.9), paint.paint((0.85, 0.85, 0.85), 0.95))
    booth.lamp("TooClose", (3.5, 6.45, 1.2), 40)
    booth.lamp("Dim", (-1, 2, 3), 12)
    booth.controls(
        "Bright light",
        "The balls shine from half to 16 times as bright as white paper.\nWithout tone mapping they turn flat; bloom makes the bright ones glow.",
        ["render_tone_mapping", "render_bloom", "render_bloom_strength"],
        [("Bloom on", "render_bloom true"), ("Bloom off", "render_bloom false")],
    )


def particles(booth):
    """What flies here is played by modules/playground/scripts/client.lua."""
    paint = booth.materials
    booth.box("Anvil", (-3.9, 2.4, 0), (-3.1, 2.8, 0.7), paint.metal)
    booth.cylinder("Chimney", (-2.6, 6.6, 0), 0.4, 1.3, paint.edge, top_radius=0.3)
    booth.cylinder("Basin", (1.2, 5.6, 0), 1.1, 0.35, paint.wall, sides=32)
    booth.cylinder("Water", (1.2, 5.6, 0.35), 0.95, 0.01, paint.paint((0.02, 0.08, 0.12), 0.05), sides=32)
    booth.cylinder("Spout", (1.2, 5.6, 0.36), 0.07, 0.5, paint.brass, sides=12)
    booth.cylinder("Scorch", (-0.9, 3.4, 0), 0.8, 0.012, paint.paint((0.02, 0.02, 0.02), 0.95), sides=24)
    booth.controls(
        "Particles",
        "Sparks, smoke, a fountain, and an explosion loop here. The first two buttons fill the middle of the street with 100000 more.\nRaise the limit first if you set the numbers yourself.",
        [
            "render_particles_max",
            "render_debug_particles",
            "render_debug_particles_collide",
            "render_debug_effects",
            "render_effect_lights",
        ],
        [
            ("Dust", "render_particles_max 131072; render_debug_particles 100000; render_debug_particles_collide false"),
            ("Rain", "render_particles_max 131072; render_debug_particles 100000; render_debug_particles_collide true"),
            ("Stop", "render_debug_particles 0; render_debug_particles_collide false; render_debug_effects false; render_particles_max 4096"),
        ],
    )


def snow(booth):
    paint = booth.materials
    # A house with its door in front and a window on its right.
    left, right, front, back, height, thick = -5, -0.8, 4.2, 8.2, 2.7, 0.2
    middle = (left + right) / 2
    door = (-3.5, -2.3)
    walls = (
        ((left, back - thick, 0), (right, back, height)),
        ((left, front, 0), (left + thick, back - thick, height)),
        ((left + thick, front, 0), (door[0], front + thick, height)),
        ((door[1], front, 0), (right, front + thick, height)),
        ((door[0], front, 2.2), (door[1], front + thick, height)),
        ((right - thick, front + thick, 0), (right, back - thick, 0.95)),
        ((right - thick, front + thick, 2), (right, back - thick, height)),
        ((right - thick, front + thick, 0.95), (right, front + 1.3, 2)),
        ((right - thick, back - 1.3, 0.95), (right, back - thick, 2)),
    )
    for low, high in walls:
        booth.box("House", low, high, paint.wood)
    booth.box("HouseFloor", (left + thick, front + thick, 0), (right - thick, back - thick, 0.03), paint.concrete)
    ridge, eave, over, slab = 4, height - 0.25, 0.45, 0.18
    depth = (front - over, back + 0.1)
    booth.prism("RoofLeft", [(left - over, eave - slab), (middle, ridge - slab), (middle, ridge), (left - over, eave)], depth, paint.edge)
    booth.prism("RoofRight", [(middle, ridge - slab), (right + over, eave - slab), (right + over, eave), (middle, ridge)], depth, paint.edge)
    for y in (front, back - thick):
        booth.prism("Gable", [(left, height), (right, height), (middle, ridge - slab)], (y, y + thick), paint.wood)
    booth.box("Table", (-2.2, 6.6, 0.03), (-1.3, 7.6, 0.75), paint.wood)
    booth.lamp("HouseLamp", (middle, (front + back) / 2, 2.2), 45, color=(1, 0.75, 0.45))
    booth.ball("HouseBulb", (middle, (front + back) / 2, 2.4), 0.07, paint.glow((1, 0.75, 0.45), 4), no_collision=True)
    # A roof with no walls.
    for x in (2, 5):
        for y in (4.6, 7.4):
            booth.box("ShelterPost", (x - 0.07, y - 0.07, 0), (x + 0.07, y + 0.07, 2.4), paint.wood)
    booth.box("ShelterRoof", (1.6, 4.2, 2.4), (5.4, 7.8, 2.52), paint.wood)
    booth.box("Bench", (2.4, 6.4, 0), (4.6, 6.9, 0.45), paint.wood)
    for x, y, size in ((-8, 6.8, 1.2), (-6.9, 3, 0.8), (7.3, 7.6, 1.3), (8.6, 5.2, 0.9)):
        booth.cylinder("Trunk", (x, y, 0), 0.12 * size, 0.6 * size, paint.wood, sides=10)
        for part in range(3):
            # No steeper than snow holds on.
            radius = (1.05 - 0.22 * part) * size
            booth.cylinder("Tree", (x, y, (0.5 + 0.5 * part) * size), radius, 0.95 * radius, paint.leaves, top_radius=0.02, sides=14)
    # Nothing lies near a fire, however cold it is.
    fire = (-7.2, 5)
    booth.cylinder("FireRing", (*fire, 0), 0.5, 0.15, paint.concrete, sides=14)
    booth.ball("Fire", (*fire, 0.2), 0.3, paint.glow((1, 0.4, 0.1), 5), no_collision=True)
    booth.lamp("FireLight", (*fire, 0.7), 40, color=(1, 0.5, 0.2))
    booth.entity("FireHeat", "warm_spot", (*fire, 0), radius=2.0)
    booth.controls(
        "Falling snow",
        "It snows all over. Go into the house and under the shelter: no flake comes in but by the door and window.\nMore particles make thicker snow.",
        ["render_weather", "render_particles_max", "sv_weather_temperature", "sv_weather_precipitation_amount", "sv_weather_wind_speed", "sv_weather_wind_azimuth_degrees"],
        [("Light", "render_weather true; render_particles_max 4096"), ("Thick", "render_weather true; render_particles_max 16384"), ("None", "render_weather false")],
    )
    booth.panel(
        "Snow on the ground",
        "Blows in at the door, slides off what is steep, melts first where it is warm. Walk, run, jump, and throw grenades in it.\nThe buttons change the whole map, for all players.",
        # Behind the beam, which it is too tall to stand under.
        (-booth.half + 1.6, 1.1, 0),
        0.35,
        [
            "sv_snow_depth_min",
            "sv_snow_depth_max",
            "sv_snow_fill_seconds",
            "sv_snow_melt_seconds",
            "sv_snow_dry_seconds",
            "sv_snow_footprints",
            "sv_snow_footprint_depth",
            "sv_snow_print_fill",
            "sv_snow_frost",
            "sv_snow_bare_share",
            "render_snow",
            "render_snow_surface",
        ],
        [
            ("Dusting", "sv_snow_override true; sv_snow_depth_max 0.006; sv_snow_depth_min 0.006"),
            ("8 cm", "sv_snow_override true; sv_snow_depth_max 0.08; sv_snow_depth_min 0.08"),
            ("30 cm", "sv_snow_override true; sv_snow_depth_max 0.3; sv_snow_depth_min 0.3"),
            ("Rain", "sv_weather_override true; sv_weather_temperature 10; sv_weather_precipitation rain; sv_weather_precipitation_amount 1; sv_snow_override true; sv_snow_depth_min 0; sv_weather_lightning -1"),
            ("Storm", "sv_weather_override true; sv_weather_temperature 10; sv_weather_precipitation rain; sv_weather_precipitation_amount 1; sv_snow_override true; sv_snow_depth_min 0; sv_weather_lightning 10; sv_weather_wind_speed 7"),
            ("Snowfall", "sv_weather_override true; sv_weather_temperature -5; sv_weather_precipitation snow; sv_weather_precipitation_amount 1; sv_snow_override true; sv_snow_depth_max 0.2; sv_snow_depth_min 0; sv_snow_fill_seconds 60"),
            ("Thaw", "sv_weather_override true; sv_weather_temperature 10; sv_weather_precipitation_amount 0; sv_snow_override true; sv_snow_depth_min 0; sv_snow_melt_seconds 20"),
            ("Map's own", "sv_weather_override false; sv_snow_override false"),
        ],
    )


def fog(booth):
    """The balls that roll through are thrown by modules/playground/scripts/server.lua."""
    paint = booth.materials
    kerb = 0.4
    booth.box("Kerb", (-booth.half, 1.2, 0), (booth.half, 1.5, kerb), paint.edge)
    low, high = 1.5, booth.depth
    # Sizes follow the map's axes, and booths face across them.
    size = [high - low - 0.02, 2 * booth.half - 0.02, 0.55]
    booth.entity("Fog", "ground_fog", (0, (low + high) / 2, 0), size=size, density=3.5, color=[0.85, 0.9, 1.0])
    booth.box("Crate", (-3.6, 5.6, 0), (-2.6, 6.6, 1), paint.wood, turn=0.3)
    booth.box("Crate", (-2.3, 6.4, 0), (-1.7, 7, 0.6), paint.wood, turn=-0.4)
    for i in range(3):
        booth.box("Step", (1.6 + 0.45 * i, 4.6, 0), (4.6, 7.4, 0.3 * (i + 1)), paint.concrete)
    for x, y in ((-4, 3.2), (0.3, 6.8)):
        booth.cylinder("Pillar", (x, y, 0), 0.25, 2.4, paint.concrete)
    booth.lamp("Blue", (-0.9, 7.2, 1.1), 35, color=(0.25, 0.45, 1), dynamic=True, reach=6)
    booth.lamp("Orange", (-4.3, 5.4, 0.9), 25, color=(1, 0.5, 0.15), dynamic=True, reach=5)
    booth.controls(
        "Ground fog",
        "Step over the kerb and run through it, or throw a grenade in (key 4). Balls roll through by themselves.",
        ["render_ground_fog", "render_ground_fog_steps", "render_ground_fog_half_resolution"],
        [("Fog on", "render_ground_fog true; sv_ground_fog true"), ("Fog off", "render_ground_fog false")],
        y=0.5,
    )


def movers(booth):
    """The balls on the steps are dropped by modules/playground/scripts/server.lua."""
    paint = booth.materials
    # A room under a balcony, with a door, and a lift up beside it.
    booth.box("Balcony", (-2.8, 5, 2.4), (1.2, 8, 2.6), paint.concrete)
    booth.box("RoomLeft", (-2.8, 5, 0), (-2.6, 8, 2.4), paint.wall)
    booth.box("RoomRight", (1, 5, 0), (1.2, 8, 2.4), paint.wall)
    booth.box("RoomFront", (-2.6, 5, 0), (-1.4, 5.2, 2.4), paint.wall)
    booth.box("RoomFront", (-0.2, 5, 0), (1, 5.2, 2.4), paint.wall)
    booth.box("RoomLintel", (-1.4, 5, 2.15), (-0.2, 5.2, 2.4), paint.wall)
    booth.lamp("RoomLamp", (-0.8, 6.6, 2), 35)
    booth.box("Door", (-1.38, 5.05, 0.02), (-0.22, 5.15, 2.13), paint.wood, pivot=(-1.38, 5.1, 0.02), **{"class": "door", "turn_degrees": 95.0, "travel_seconds": 0.6, "opens_on_touch": True, "swings_away": True})
    booth.plaque("Door", (-0.8, 5, 2.28), 0.14)
    booth.box("Lift", (-4.7, 5.9, 0.02), (-2.85, 7.9, 0.14), paint.stripes, **{"class": "elevator", "move": [0.0, 0.0, 2.46], "travel_seconds": 2.0, "use_text": "Ride the lift"})
    booth.plaque("Lift", (-3.75, 8, 1.6), 0.22)
    for i, share in enumerate((1.0, 0.5, 0.25)):
        near = 0.2 + 1.05 * i
        booth.box("Platform", (-4.6, near, 0.35), (-3, near + 0.95, 0.55), paint.paint((0.85, 0.35, 0.05)), **{"class": "platform", "move": booth.direction(3.6, 0, 0), "travel_seconds": 3.0, "wait_seconds": 1.0, "carry_multiplier": share})
        booth.text(f"{round(share * 100)}%", (1.15, near + 0.47, 0.006), 0.4, paint.ink, turn=FLAT)
    for x, z in ((1.6, 0.0), (2.6, 0.0), (3.6, 0.0), (2.1, 0.81), (3.1, 0.81)):
        booth.box("Crate", (x, 6.6, z), (x + 0.8, 7.4, z + 0.8), paint.wood, **{"class": "breakable", "health": 60.0, "restore_seconds": 5.0})
    booth.plaque("Shoot these", (3, 8, 2.2), 0.22)
    # A gate before the crates, which only the button and, from inside, the mat open.
    booth.box("ButtonPost", (1.25, 5.4, 0), (1.6, 5.6, 1.2), paint.concrete)
    booth.box("Button", (1.34, 5.34, 0.98), (1.51, 5.4, 1.12), paint.glow((1, 0.1, 0.05), 1.5), **{"class": "door", "move": booth.direction(0, 0.04, 0), "travel_seconds": 0.1, "wait_seconds": 0.5, "use_text": "Open the gate", "target": "crates_gate"})
    booth.box("Gate", (1.62, 5.5, 0.02), (4.6, 5.58, 1.1), paint.stripes, **{"class": "door", "move": [0.0, 0.0, -1.06], "travel_seconds": 0.6, "wait_seconds": 4.0, "targetname": "crates_gate", "opens_on_use": False})
    booth.box("Mat", (1.65, 5.65, 0), (4.6, 6.55, 0.01), paint.carpet)
    # Sizes follow the map's axes, and booths face across them.
    booth.entity("MatArea", "trigger_multiple", (3.12, 6.1, 0), size=[0.9, 2.95, 2.0], target="crates_gate", wait=1.0)
    for i in range(4):
        booth.box("BallStep", (3.4, 4.7 - 0.45 * i, 0), (4.6, 5.15 - 0.45 * i, 1.4 - 0.35 * i), paint.concrete)
    booth.controls(
        "Doors, lifts and balls",
        "Walk into the door from either side: it swings away from you. Use the striped lift while standing on it: a hint names the key. The red button opens the gate to the crates, and the mat behind it lets you out again. Ride the orange platforms: they take you along by the share painted beside them.\nBalls drop down the steps by themselves; shoot the crates to break them; they come back.",
        ["sv_mover_use_distance_max", "sv_mover_carry_multiplier", "sv_mover_velocity_kept_multiplier", "sv_gravity"],
    )


def sound(booth):
    paint = booth.materials
    half, top, front, rooms = booth.half, 3.2, 3.4, 6.8
    for label, left, right, thick, material in (
        ("Concrete", -half, -2.9, 0.2, paint.concrete),
        ("Thin wood", -2.9, -1.1, 0.03, paint.wood),
        ("Thick wood", -1.1, 0.7, 0.3, paint.wood),
    ):
        booth.box("Wall", (left, front - thick / 2, 0), (right, front + thick / 2, top), material)
        booth.plaque(label, ((left + right) / 2, front - thick / 2, 2.6), 0.22)
    booth.box("Wall", (3.2, front - 0.1, 0), (half, front + 0.1, top), paint.concrete)
    booth.box("DoorPost", (1.75, front - 0.1, 0), (1.95, front + 0.1, top), paint.concrete)
    booth.box("DoorLintel", (1.95, front - 0.1, 2.3), (3.2, front + 0.1, top), paint.concrete)
    booth.box("GapLintel", (0.7, front - 0.1, 2.6), (1.75, front + 0.1, top), paint.concrete)
    booth.box("Door", (1.97, front - 0.04, 0.02), (3.18, front + 0.04, 2.28), paint.wood, pivot=(1.97, front, 0.02), **{"class": "platform", "turn_degrees": 90.0, "travel_seconds": 1.0, "wait_seconds": 2.0})
    # Two rooms of about one size: one rings, one swallows sound.
    for left, right in ((-half, -3), (-1.8, 1.8), (3, half)):
        booth.box("RoomsFront", (left, rooms, 0), (right, rooms + 0.2, top), paint.concrete)
    for left in (-3, 1.8):
        booth.box("RoomsLintel", (left, rooms, 2.3), (left + 1.2, rooms + 0.2, top), paint.concrete)
    inside, back = rooms + 0.2, booth.depth
    booth.box("RoomsDivider", (-0.15, inside, 0), (0.15, back, top), paint.concrete)
    lining = 0.05
    booth.box("DryFloor", (0.15, inside, 0), (half, back, 0.02), paint.carpet)
    booth.box("DryCeiling", (0.15, inside, top - lining), (half, back, top), paint.carpet)
    booth.box("DryLeft", (0.15, inside, 0.02), (0.15 + lining, back, top - lining), paint.carpet)
    booth.box("DryRight", (half - lining, inside, 0.02), (half, back, top - lining), paint.carpet)
    booth.box("DryBack", (0.15 + lining, back - lining, 0.02), (half - lining, back, top - lining), paint.carpet)
    booth.box("Ceiling", (-half, front + 0.15, top), (half, back, top + 0.2), paint.concrete)
    booth.plaque("Bare room", (-2.4, rooms, 2.75), 0.24)
    booth.plaque("Carpet room", (2.4, rooms, 2.75), 0.24)
    booth.ceiling_lamp("Lamp0", -1, 5.1, top, 60)
    booth.ceiling_lamp("Lamp1", -2.5, 10, top, 80)
    booth.ceiling_lamp("Lamp2", 2.5, 10, top - lining, 80)
    noise = "/assets/dev/test_noise"
    booth.controls(
        "Sound",
        "Play the noise here, then walk behind each wall, past the gap and the swinging door, and into both rooms.\nWear headphones.",
        ["audio_occlusion", "audio_pathing", "audio_reverb", "audio_reverb_volume", "audio_reverb_covered_share", "audio_output_mode", "audio_volume"],
        [
            ("Noise here", f"audio_stop; audio_play_here {noise}"),
            ("Noise round me", f"audio_stop; audio_play_orbit {noise}"),
            ("Tone here", "audio_stop; audio_play_here /assets/dev/test_tone"),
            ("Stop", "audio_stop"),
        ],
    )


# Each side's booths, from the start of the street: what builds it, its sign,
# its accent colour, and how it differs from an ordinary booth.
BOOTHS = {
    "left": [
        (sky, "Sky and sun", (1, 0.7, 0.2), {"back": 1.0}),
        (reflections, "Reflections", (0.3, 0.7, 1), {"roof": True}),
        (particles, "Particles", (1, 0.4, 0.15), {"floor": "dark_floor", "wall": "dark_wall"}),
        (look, "Bright light", (1, 0.2, 0.5), {"roof": True, "floor": "dark_floor", "wall": "dark_wall"}),
        (lights, "Lights", (1, 0.9, 0.5), {"roof": True}),
        (snow, "Snow", (0.75, 0.9, 1), {"slots": 2, "depth": 9.0, "floor": "grass", "back": 2.2}),
    ],
    "right": [
        (materials, "Materials", (0.95, 0.6, 0.25), {"roof": True}),
        (glass, "Glass", (0.4, 0.9, 0.8), {"roof": True}),
        (skin, "Skin and wax", (1, 0.55, 0.45), {"roof": True, "wall": "edge"}),
        (relief, "Relief", (0.8, 0.35, 0.2), {"roof": True}),
        (fog, "Ground fog", (0.6, 0.7, 0.9), {"floor": "dark_floor", "wall": "edge"}),
        (movers, "Doors and lifts", (0.9, 0.8, 0.2), {}),
        (sound, "Sound", (0.5, 0.9, 0.4), {"depth": 13.6}),
    ],
}


def build_booths(paint):
    for side, booths in BOOTHS.items():
        slot = 0
        for build, title, accent, options in booths:
            options = {key: getattr(paint, value) if key in ("floor", "wall") else value for key, value in options.items()}
            booth = Booth(build.__name__.capitalize(), title, side, slot, accent, paint, **options)
            build(booth)
            slot += options.get("slots", 1)


def build_street(street):
    """The road, the ground beside it, and the walls round everything."""
    paint = street.materials
    street.box("Road", (-STREET_HALF_WIDTH, STREET_START, -0.5), (STREET_HALF_WIDTH, STREET_END, 0), paint.street)
    # A little lower than the floors on it, which hide it.
    street.box("Grass", (-EDGE, STREET_START, -1), (EDGE, STREET_END, -0.02), paint.grass)
    for low, high in (((-EDGE - WALL, STREET_START), (-EDGE, FIELD_END)), ((EDGE, STREET_START), (EDGE + WALL, FIELD_END)), ((-EDGE, STREET_START - WALL), (EDGE, STREET_START)), ((-EDGE, FIELD_END), (EDGE, FIELD_END + WALL))):
        street.box("Edge", (*low, -1), (*high, EDGE_HEIGHT), paint.edge)
    for x in (-1.8, -0.6, 0.6, 1.8):
        street.entity("Spawn", "player_spawn", (x, STREET_START + 4, 0.01), turn=math.pi)
    street.entity("Modules", "map_modules", (0, STREET_START + 2, 1), modules="playground")
    # Off in the game, but this map is here to show them.
    street.entity("Settings", "map_settings", (0, STREET_START + 2, 1.5), defaults="render_bloom true; render_ground_fog true")
    street.panel(
        "Welcome to the playground",
        "Every booth shows one thing the engine does, with a panel like this one to change it.\nAim at a control and click with the fire button. A dot marks what you changed, and Reset puts it back. Changes stay until you reset them.\nF carries a light: a torch, a pinpoint, a lamp, then none.",
        (-2.9, STREET_START + 9, 0),
        turn=0.3,
        cvars=("hud_stats", "hud_frame_profile", "mouse_sensitivity", "audio_volume"),
    )


# Heights and gaps suit MovementParams' defaults: a jump rises 1.12 m, 0.45 m
# more crouched, and carries a runner 4.29 m, plus the 0.8 m they are wide.
GAPS = (2.5, 3.5, 4.4, 5.4)
SLOPES = (20, 35, 45, 50)
SLOPE_WALKABLE_MAX = 45.6
FULL_SPEED_JUMP = 4.35
# Buttons that play a technique (src/client/TechniqueDemo.zig), and how fast time runs meanwhile.
TECHNIQUES = (
    ("Bunnyhop", "bunnyhop"),
    ("Ground strafe", "ground_strafe"),
    ("SGS", "standup_ground_strafe"),
    ("BGS", "bunnyhop_ground_strafe"),
    ("Long jump", "long_jump"),
    ("Count jump", "count_jump"),
    ("Crouch jump", "crouch_jump"),
    ("Soft landing", "soft_landing"),
    ("Edgebug", "edgebug"),
    ("Surf", "surf"),
)
TECHNIQUE_PACES = (("Slow motion", 0.2), ("Half speed", 0.5), ("Real time", 1))


def build_yard(yard):
    """A yard to move in; X as the game's, Y from the end of the street."""
    paint = yard.materials
    length = YARD_END - STREET_END
    blue, tan, rust = paint.paint((0.2, 0.36, 0.55), 0.8), paint.paint((0.6, 0.45, 0.26), 0.8), paint.paint((0.55, 0.2, 0.12), 0.8)
    yard.box("Ground", (-EDGE, 0, -0.5), (EDGE, length, 0), paint.floor)
    # Shut off the grass behind the booths.
    for x in ((-EDGE, -STREET_HALF_WIDTH), (STREET_HALF_WIDTH, EDGE)):
        yard.box("Wall", (x[0], 0.2, 0), (x[1], 0.4, EDGE_HEIGHT), paint.edge)

    # Gaps, each wider than the last.
    left, right, top = -21, -18, 1.2
    y = 2.5
    for i in range(3):
        yard.box("GapStair", (left, y, 0), (right, y + 0.4, 0.3 * (i + 1)), blue)
        y += 0.4
    for i, gap in enumerate((*GAPS, None)):
        run = 6 if i == 0 else 4.5
        yard.box("GapPlatform", (left, y, 0), (right, y + run, top), blue)
        y += run
        if gap:
            yard.text(f"{gap:g} m", ((left + right) / 2, y - 0.4, top + 0.006), 0.4, paint.sign, turn=FLAT)
            y += gap

    # Boxes to step on, jump on, and crouch-jump on.
    for i, (height, label) in enumerate(((0.4, "Step 0.4"), (0.8, "Jump 0.8"), (1.1, "Jump 1.1"), (1.5, "Crouch jump 1.5"))):
        yard.box("JumpBox", (-15.4, 5 + 4 * i, 0), (-12.2, 7 + 4 * i, height), tan)
        yard.text(label, (-13.8, 4.994 + 4 * i, height - 0.2), 0.28, paint.ink)
    # A tunnel only a crouched player fits.
    yard.box("TunnelSide", (-15, 23, 0), (-14.6, 31, 1.4), rust)
    yard.box("TunnelSide", (-13, 23, 0), (-12.6, 31, 1.4), rust)
    yard.box("TunnelRoof", (-14.6, 23, 1.05), (-13, 31, 1.4), rust)
    yard.text("Crouch", (-13.8, 22.994, 1.22), 0.26, paint.sign)

    # Ramps of several slopes up to one platform, and stairs down behind it.
    height, back = 2.4, 16
    for i, degrees in enumerate(SLOPES):
        x = -9 + 2.6 * i
        foot = back - height / math.tan(math.radians(degrees))
        yard.ramp("Ramp", (x, x + 2.4), (foot, back), height, rust if degrees > SLOPE_WALKABLE_MAX else blue)
        yard.text(f"{degrees} deg", (x + 1.2, foot - 0.6, 0.006), 0.4, paint.ink, turn=FLAT)
    yard.box("RampPlatform", (-9, back, 0), (1.2, back + 4, height), paint.concrete)
    for i in range(5):
        yard.box("Stair", (-6, back + 4 + 0.45 * i, 0), (-2, back + 4.45 + 0.45 * i, height - 0.4 * (i + 1)), tan)

    # A ridge to surf along, dropped onto from the platform before it.
    peak, ridge, start, end = 9, 3.0, 6.4, 36
    for i in range(9):
        yard.box("SurfStair", (peak - 6.1 + 0.4 * i, 4, 0), (peak - 5.7 + 0.4 * i, start, 0.4 * (i + 1)), tan)
    yard.box("SurfStart", (peak - 2.5, 3, 0), (peak + 2.5, start, 3.6), tan)
    reach = ridge / math.tan(math.radians(60))
    yard.prism("SurfRidge", [(peak - reach, 0), (peak + reach, 0), (peak, ridge)], (start, end), paint.paint((0.25, 0.35, 0.65), 0.5))
    yard.text("Surf", (peak, 2.994, 3), 0.7, paint.ink)

    # A tower to drop from, over a ledge whose edge stops a fall, and a box only a crouch jump gets onto.
    left, right, front, tower = -15, -12, 37, 4.0
    for i in range(10):
        yard.box("TowerStair", (left, front - 4 + 0.4 * i, 0), (right, front - 3.6 + 0.4 * i, 0.4 * (i + 1)), tan)
    yard.box("Tower", (left, front, 0), (right, front + 3, tower), rust)
    yard.box("EdgebugLedge", (left, front + 4.6, 0), (right, front + 5.6, 0.8), blue)
    yard.text("Edgebug", ((left + right) / 2, front + 7, 0.006), 0.5, paint.ink, turn=FLAT)
    yard.text("Soft landing", (-8.5, front + 0.3, 0.006), 0.5, paint.ink, turn=FLAT)
    yard.box("CrouchJumpBox", (-4, 36, 0), (-1, 38.5, 1.55), tan)
    yard.text("Crouch jump 1.55", (-2.5, 35.994, 1.3), 0.28, paint.ink)

    # A wall with a ladder up it.
    left, right, front, top = 2, 6, 35, 5.0
    yard.box("LadderTower", (left, front, 0), (right, front + 3, top), rust)
    middle, half, out = (left + right) / 2, 0.4, 0.08
    for x in (middle - half, middle + half):
        yard.box("LadderRail", (x - 0.03, front - out, 0), (x + 0.03, front, top), paint.metal, no_collision=True)
    for i in range(round(top / 0.3) - 1):
        yard.box("LadderRung", (middle - half, front - out, 0.3 * (i + 1) - 0.02), (middle + half, front - out + 0.04, 0.3 * (i + 1) + 0.02), paint.metal, no_collision=True)
    yard.entity("Ladder", "ladder", (middle, front - out / 2, 0), size=[2 * half + 0.06, out, top])
    yard.text("Ladder", (middle + 1.2, front - 0.006, 1.8), 0.4, paint.ink)

    # Where the techniques start. Turned by pi, a place faces down the yard.
    ahead = math.pi
    for location, turn, techniques in (
        ((17.5, 1.5, 0), ahead, "bunnyhop ground_strafe standup_ground_strafe bunnyhop_ground_strafe"),
        ((20.5, 2, 0), ahead, "long_jump count_jump"),
        ((-2.5, 32.5, 0), ahead, "crouch_jump"),
        ((left + 0.6, front + 1.5, tower), math.pi / 2, "soft_landing"),
        (((left + right) / 2, front + 0.6, tower), ahead, "edgebug"),
        # A little away from the ridge, which is down its side: that gains speed.
        ((8.2, 4, 3.6), ahead + math.radians(5), "surf"),
    ):
        yard.entity("TechniquePlace", "technique_place", location, turn, techniques=techniques)

    # A straight run marked at every full-speed jump.
    for i in range(11):
        y = 3 + FULL_SPEED_JUMP * i
        yard.box("HopMark", (15, y, 0), (20, y + 0.25, 0.012), paint.sign if i % 2 else paint.stripes, no_collision=True)
    yard.text("Bunnyhop", (17.5, 1.8, 0.006), 0.7, paint.ink, turn=FLAT)

    for x, y in ((-10, 2), (-10.5, 26), (4, 22), (13, 8), (13, 30), (-16.5, 34)):
        yard.cylinder("LampPost", (x, y + 0.5, 0), 0.06, 4.7, paint.metal, sides=10)
        yard.night_lamp(x, y, 4.5, 150)

    yard.panel(
        "Moving and jumping",
        "Gaps, boxes, and a tunnel to the left, ramps ahead, a surf ridge and a bunnyhop strip to the right.\nThe red ramp is just too steep to walk up. The last gap needs air strafing.",
        (3.4, 1.6, 0),
        turn=-0.35,
        cvars=(
            "sv_auto_bunnyhop",
            "sv_ground_speed",
            "sv_ground_acceleration",
            "sv_ground_friction",
            "sv_air_acceleration",
            "sv_air_input_speed_max",
            "sv_jump_speed",
            "sv_gravity",
            "sv_slope_degrees_max",
            "sv_crouch_tap_height",
            "sv_edge_soft_landing_window_seconds",
        ),
    )
    for location, turn, air_acceleration, what in (
        ((-5, 2.6, 0), 0.35, 10, "what matches are played with"),
        ((-2.1, 3.3, 0), 0.2, 100, "what surf and strafe servers use"),
    ):
        presets = [(label, f"technique_play {name} {air_acceleration}") for label, name in TECHNIQUES]
        presets += [(label, f"technique_time_multiplier {pace}") for label, pace in TECHNIQUE_PACES]
        yard.panel(
            f"Watch techniques: air acceleration {air_acceleration}",
            f"Each button plays a technique with your own keys and view, at {air_acceleration}, {what}.\nAny movement key stops it. Your settings stay as they are.",
            location,
            turn=turn,
            presets=presets,
        )
    yard.panel(
        "Crouching",
        "Agon crouches in 0.2 seconds and stands up in 0.1. CS 1.6 takes 0.4 to crouch and stands up at once, steers a third as well in the air while crouched, and jumps no higher for it. Try both, here and through the tunnel.\nThe easier SGS counts a crouch notch that comes before Ctrl is up.",
        (-11, 21, 0),
        cvars=("sv_crouch_down_seconds", "sv_crouch_up_seconds", "sv_crouch_speed_multiplier", "sv_crouch_air_speed_multiplier", "sv_jump_crouched_extra_height", "sv_crouch_speed_blend", "sv_crouch_early_window_seconds"),
        presets=(
            ("Agon", "sv_crouch_down_seconds 0.2; sv_crouch_up_seconds 0.1; sv_crouch_air_speed_multiplier 1; sv_jump_crouched_extra_height 0.06"),
            ("As CS 1.6", "sv_crouch_down_seconds 0.4; sv_crouch_up_seconds 0; sv_crouch_air_speed_multiplier 0.333; sv_jump_crouched_extra_height 0"),
            ("Easier SGS", "sv_crouch_early_window_seconds 0.05"),
        ),
    )
    yard.panel(
        "Ladders",
        "Walk into it to climb: forward goes up, and down when you look down or away. No key holds you there, and a jump throws you off backwards.\nLook up and to the side with W and A or D held to climb faster, as in CS.",
        (0.4, 33.6, 0),
        turn=0.3,
        cvars=("sv_ladder_speed", "sv_ladder_jump_speed"),
    )


def build_snow_field(field):
    """Level ground to try snow on; X as the game's, Y from the end of the yard."""
    paint = field.materials
    length = FIELD_END - YARD_END
    field.box("Ground", (-EDGE, WALL, -0.5), (EDGE, length, 0), paint.paint((0.16, 0.2, 0.09), 0.95))
    field.box("Doorstep", (-EDGE, 0, -0.5), (EDGE, WALL, 0), paint.floor)
    for low, high in ((-EDGE, -FIELD_DOOR), (FIELD_DOOR, EDGE)):
        field.box("Wall", (low, 0, 0), (high, WALL, EDGE_HEIGHT), paint.edge)
    for x, y in ((-12, 12), (12, 12), (-12, 30), (12, 30)):
        field.cylinder("LampPost", (x, y + 0.5, 0), 0.06, 4.7, paint.metal, sides=10)
        field.night_lamp(x, y, 4.5, 150)
    # A door on its own, in the open, to push the snow both ways.
    for low, high in ((-6.2, -6), (-4.8, -4.6)):
        field.box("DoorPost", (low, 7.9, 0), (high, 8.1, 2.35), paint.concrete)
    field.box("DoorLintel", (-6.2, 7.9, 2.15), (-4.6, 8.1, 2.35), paint.concrete)
    field.box("Door", (-5.98, 7.95, 0.02), (-4.82, 8.05, 2.13), paint.wood, pivot=(-5.98, 8, 0.02), **{"class": "door", "turn_degrees": 95.0, "travel_seconds": 0.6, "opens_on_touch": True, "swings_away": True})
    field.panel(
        "Snow and wind",
        "A strong wind picks loose snow up and blows it low over the ground, in gusts. Walls keep it off.\nWalk into the door from either side: it pushes the snow aside. Shoot the ground at a slant, drop a magazine by reloading, and cut with the knife from near and far.",
        (-2.6, 5.5, 0),
        turn=0.35,
        cvars=("sv_weather_wind_speed", "sv_weather_wind_gustiness", "sv_weather_wind_azimuth_degrees", "sv_weather_clouds", "sv_weather_haze", "sv_weather_lightning", "render_weather"),
        presets=(
            ("Still", f"{COLD}; sv_weather_wind_speed 0"),
            ("Windy", f"{COLD}; sv_weather_wind_speed 8"),
            ("Storm", f"{COLD}; sv_weather_wind_speed 14"),
        ),
    )
    field.panel(
        "Deep snow",
        "Deep snow has a surface of its own on every floor of the map: every centimetre near you has its own height. Feet press it down, and what is too steep slides.\nWalk, run, jump, and throw grenades. Look at a print from close up, with the sun low or a torch from the side. Each switch takes one part of it away.",
        (2.4, 5.5, 0),
        turn=-0.35,
        cvars=(
            "render_snow_surface",
            "render_snow_surface_fine",
            "render_snow_surface_cell_centimeters",
            "render_snow_surface_slides",
            "render_snow_surface_shadows",
            "render_snow_surface_grain",
        ),
        presets=(
            ("20 cm", f"{COLD}; sv_snow_depth_max 0.2; sv_snow_depth_min 0.2"),
            ("45 cm", f"{COLD}; sv_snow_depth_max 0.45; sv_snow_depth_min 0.45"),
            ("No snow", f"{COLD}; sv_snow_depth_min 0; sv_snow_depth_max 0"),
            ("Its own surface", "render_snow_surface true"),
            ("Only painted", "render_snow_surface false"),
            ("Map's own", "sv_weather_override false; sv_snow_override false"),
        ),
    )

    # A corner and crates with gaps between them, for snow that is thrown to stick to.
    field.box("Wall", (5, 21, 0), (11, 21.25, 3.2), paint.concrete)
    field.box("Wall", (10.75, 16.5, 0), (11, 21, 3.2), paint.wood)
    for low, size in (((9.1, 19.3), 1.2), ((7.7, 19.4), 1.2), ((6.4, 19.2), 1.2), ((8.3, 19.35, 1.2), 1.1)):
        x, y, *up = low
        z = up[0] if up else 0
        field.box("Crate", (x, y, z), (x + size, y + size, z + size), paint.wood)
    field.box("Plate", (5.2, 16.6, 0), (6.7, 16.68, 1.6), paint.metal)
    field.panel(
        "Snow that sticks",
        "Throw a grenade into the corner: snow flies onto the walls and the crates. Shoot it off again, or let another grenade blow it away.\nThe colder it is, the less of it sticks and the longer it stays. Between the crates are gaps of 10 and 20 cm.",
        (4.6, 13.6, 0),
        turn=-0.35,
        cvars=("sv_weather_temperature", "sv_weather_wind_speed", "sv_snow_depth_max"),
        presets=(
            ("Hard frost", f"{COLD}; sv_weather_temperature -20; sv_snow_depth_max 0.45; sv_snow_depth_min 0.45"),
            ("Just freezing", f"{COLD}; sv_weather_temperature -1; sv_snow_depth_max 0.45; sv_snow_depth_min 0.45"),
            ("Thaw", f"{COLD}; sv_weather_temperature 3"),
            ("Grenades without end", "sv_infinite_ammo 2"),
        ),
    )

    # A barn whose roof is steep enough for snow to slide off, over a drop on both sides.
    left, right, front, back, eave, ridge, over, slab = -20.4, -14.6, 17, 27, 3.6, 6, 0.5, 0.2
    middle = (left + right) / 2
    field.box("Barn", (left, front, 0), (right, back, eave), paint.wood)
    for y in (front, back - 0.2):
        field.prism("BarnGable", [(left, eave), (right, eave), (middle, ridge - slab)], (y, y + 0.2), paint.wood)
    sides = [(left - over, eave - slab), (middle, ridge - slab), (middle, ridge), (left - over, eave)]
    field.prism("BarnRoof", sides, (front - over, back + over), paint.edge)
    field.prism("BarnRoof", [(2 * middle - x, z) for x, z in reversed(sides)], (front - over, back + over), paint.edge)
    field.panel(
        "Snow off roofs",
        "On a roof this steep, deep snow does not hold: a slab breaks off, slides over the edge, and comes down in lumps.\nThrow a grenade at the roof, keep shooting it, or wait below.",
        (-10.4, 17.5, 0),
        turn=0.35,
        cvars=("sv_snow_slide_seconds", "sv_snow_slide_shot_chance", "sv_snow_slide_chain_chance", "sv_snow_slide_chain_seconds_max", "sv_snow_slide_raggedness_min", "sv_snow_slide_raggedness_max", "sv_snow_depth_max", "sv_weather_temperature"),
        presets=(
            ("45 cm", f"{COLD}; sv_snow_depth_max 0.45; sv_snow_depth_min 0.45"),
            ("20 cm", f"{COLD}; sv_snow_depth_max 0.2; sv_snow_depth_min 0.2"),
            ("Often", "sv_snow_slide_seconds 2"),
            ("Only when shaken", "sv_snow_slide_seconds 0"),
            ("By every shot", "sv_snow_slide_shot_chance 1"),
            ("One at a time", "sv_snow_slide_chain_chance 0"),
            ("Chains", "sv_snow_slide_chain_chance 0.9"),
            ("Clean cuts", "sv_snow_slide_raggedness_min 0; sv_snow_slide_raggedness_max 0"),
            ("Torn", "sv_snow_slide_raggedness_min 1; sv_snow_slide_raggedness_max 1"),
            ("Grenades without end", "sv_infinite_ammo 2"),
        ),
    )

    # Bins to throw into, their middles as far from the line as they say.
    left, line, half, rim = 16.5, 6, 0.8, 0.06
    field.box("ThrowLine", (left - 1.2, line - 0.05, 0), (left + 1.2, line + 0.05, 0.012), paint.sign, no_collision=True)
    for i, away in enumerate(THROWS):
        x, y, height = left + (0.5 if i % 2 else -0.5) * 1.4, line + away, 0.7
        for low, high in (
            ((x - half, y - half), (x + half, y - half + rim)),
            ((x - half, y + half - rim), (x + half, y + half)),
            ((x - half, y - half + rim), (x - half + rim, y + half - rim)),
            ((x + half - rim, y - half + rim), (x + half, y + half - rim)),
        ):
            field.box("Bin", (*low, 0), (*high, height), paint.wood)
        field.text(f"{away} m", (x, y - half - 0.006, height / 2 - 0.1), 0.34, paint.ink)
    field.panel(
        "Throwing",
        "Hit the bins. In a headset: take a grenade from the front of your belt with the grip, pull its pin by closing the other hand on it, swing, and let go. With its pin in it only drops.\nGuns and the knife fly too. Pick anything up by closing an empty hand on it.\nWith a mouse: key 4, then hold left for far, right for near, or both, and let go. G drops a gun, farther when held.",
        (13.6, 5.5, 0),
        turn=0.35,
        cvars=("sv_throw_speed_max", "sv_drop_speed_max"),
        presets=(("Grenades without end", "sv_infinite_ammo 2"), ("As many as carried", "sv_infinite_ammo 0")),
    )


# How wide the way into the snow field is to each side, m.
FIELD_DOOR = 2.5
# How far away the bins to throw into are, m.
THROWS = (4, 8, 12, 18)
COLD = "sv_weather_override true; sv_weather_temperature -5; sv_snow_override true; sv_snow_fill_seconds 1"


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    paint = Materials()
    # X and Y as the game's X and Z.
    street = Place("Street", Matrix.Rotation(math.pi, 4, "Z"), paint)
    build_street(street)
    build_booths(paint)
    build_yard(Place("Yard", street.matrix @ Matrix.Translation((0, STREET_END, 0)), paint))
    build_snow_field(Place("SnowField", street.matrix @ Matrix.Translation((0, YARD_END, 0)), paint))
    scene = bpy.context.scene
    scene["lightmap_texel_size"] = 0.08
    scene["light_probe_spacing"] = 2.0
    scene["sound_probe_spacing"] = 4.0
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(MAPS / "playground.blend"), compress=True)
    bpy.ops.export_scene.gltf(filepath=str(MAPS / "playground.glb"), export_extras=True, export_lights=True)


if __name__ == "__main__":
    main()
