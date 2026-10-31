# Making maps

Maps are made in Blender with nothing but its built-in tools: no add-ons. Everything the game needs is plain geometry, empties, and custom properties, which Blender's own glTF exporter writes out.

## Workflow

1. Build the map in Blender and save the `.blend` as `maps/<name>.blend`.
2. Export it with **File > Export > glTF 2.0** as `maps/<name>.glb`, beside the `.blend` (settings below).
3. List `maps/<name>.glb` in `map_sources` in `build.zig` once.
4. `zig build` converts it with `assetc map` into `zig-out/data/maps/<name>.agmap`, and the textures it uses into `zig-out/data/maps/<name>/`, printing any warnings, and the game loads it as the map `<name>`.

Commit both the `.blend` (what you edit) and the `.glb` (what the build reads), so building never needs Blender. Re-export after every edit. To convert by hand: `assetc map maps/<name>.glb <output folder>`.

### Export settings

Start from the exporter's defaults and check these:

| Setting | Value | Why |
|---|---|---|
| Format | glTF Binary (`.glb`) | One file. |
| Include > Data > Custom Properties | **on** (off by default) | Carries the properties below. |
| Transform > +Y Up | on (default) | The importer expects glTF's Y-up. |
| Data > Mesh > Apply Modifiers | on | The game sees what the viewport shows. |
| Data > Mesh > Normals | on (default) | Lighting and winding need them. |
| Data > Mesh > Vertex Colors > Use Vertex Color | Material (default) or Active | Exports the colour attribute. |
| Data > Mesh > UVs | on (default) | Textures need them. |
| Data > Compression, Data > Meshopt Compression | off (default) | Compressed meshes are not supported. |

## Axes and scale

One Blender unit is one metre, and players are 1.8 m tall. Blender's **Z** is up. A map's forward (the game's +Z, the way a yaw of 0 faces) is Blender's **-Y**, the side Blender's Front view looks at. The game's +X (right, facing forward) is Blender's **-X**. In short, Blender `(x, y, z)` is the game's `(-x, z, -y)`.

## Geometry

Every mesh object is drawn and is solid to players. Meshes can be any shape, concave or open; quads and n-gons are fine (the exporter triangulates them). Object transforms, parents, and mirroring (negative scale) are all baked in.

Faces are one-sided for both drawing and collision, so normals must point out of the solid: turn on **Viewport Overlays > Face Orientation** and look for red.

### Colours and materials

A surface's colour is its material's base colour times its base colour image times its vertex colours, each optional.

- **Image:** add an **Image Texture** node (PNG or JPEG) and feed it into the Principled BSDF's Base Color. The GLB embeds the image; the build converts it to `<name>/<image name>.ktx2` (characters other than letters, digits, `-`, `_`, and `.` become `_`), so two images in one map need different names. Textures repeat, so UVs may run past 0..1; give every textured mesh a UV map.
- **Vertex colours:** add a **Color Attribute** to a mesh and feed it into Base Color through a **Color Attribute** node (what Blender's Vertex Paint mode shows). To use both, join them with a **Mix** node (Color, Multiply, factor 1): the exporter writes that as the image with vertex colours.
- Untextured surfaces show a 1 m grid, for judging distance and speed.

### Collision properties

To change how a mesh object behaves, give it a checkbox: **Object Properties > Custom Properties > New**, then the gear icon: set **Type** to Boolean, name it, and tick it.

| Property | Effect | Use for |
|---|---|---|
| (none) | Drawn and solid | Walls, floors, crates. |
| `no_collision` | Drawn, players pass through | Grass, wires, small trim. |
| `no_render` | Solid to everything, not drawn | Invisible walls; smoothing a staircase into a ramp. |

A new property starts as the number 1.0; a non-zero number counts as ticked, so forgetting to change the type still works. Other custom properties on a mesh are reported as warnings, since they are most likely misspelt. More specific kinds of collision (solid to players only, for example) are planned as further properties of the same kind.

## Entities

An entity is an **Empty** with a String custom property **`class`**. Its position, and its rotation about Blender's Z, are where and which way it faces: an entity faces its local **-Y**, so an unrotated empty faces the map's forward. Every custom property, `class` included, goes to the entity as JSON for modules to read. A mesh object given a `class` becomes an entity and its mesh is dropped.

| Class | Meaning |
|---|---|
| `player_spawn` | Where players spawn; the first one is used. |

## Not imported yet

Lights (skipped with a warning), baked lightmaps, and second UV sets.

## The test map

`maps/test_level.blend` is `sim.TestLevel` made in Blender: the same walls, boxes, stairs, ramp, and surf ridge, with a `player_spawn`. Headless tests use `TestLevel`; the game runs the Blender map.
