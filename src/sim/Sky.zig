//! The sky over the map as the server sets it: plain, pointer-free data that
//! game modes change and every client draws and lights its world by. It is
//! a stack of layers drawn back to front, as the engine's `renderer.Sky`;
//! only what a game might change is here, the rest of the atmosphere is the
//! engine's Earth default.

const std = @import("std");
const core = @import("core");

const Vec3 = core.math.Vec3;
const format = core.map_format;

pub const Sky = extern struct {
    /// `layers[0..layer_count]` are drawn, farthest first.
    layers: [layers_max]Layer = defaultLayers(),
    layer_count: u32 = 2,

    pub const Error = error{InvalidSky};

    /// The most layers a sky holds, as the engine's.
    pub const layers_max = 8;
    /// The shortest sun direction accepted.
    pub const direction_length_min = 1e-3;
    /// The largest sun strength accepted, W/m^2: far past any real sun.
    pub const sun_strength_max = 1000;
    /// The largest colour channel, haze, and image tint accepted.
    pub const scale_max = 100;
    /// The largest sun disc accepted, degrees.
    pub const sun_angular_diameter_max = 90;
    /// The largest image turn accepted either way, degrees.
    pub const rotation_degrees_max = 720;

    pub const Kind = enum(u32) { none, atmosphere, image, sun, _ };

    /// One layer: `kind` says which of its parts is used; the others keep
    /// their defaults.
    pub const Layer = extern struct {
        kind: Kind = .none,
        atmosphere: Atmosphere = .{},
        image: Image = .{},
        sun: Sun = .{},

        pub fn ofAtmosphere(atmosphere: Atmosphere) Layer {
            return .{ .kind = .atmosphere, .atmosphere = atmosphere };
        }

        pub fn ofImage(image: Image) Layer {
            return .{ .kind = .image, .image = image };
        }

        pub fn ofSun(sun: Sun) Layer {
            return .{ .kind = .sun, .sun = sun };
        }
    };

    /// The planet's air; a sky holds at most one.
    pub const Atmosphere = extern struct {
        /// Multiplies the air's scattering per colour: 1 is Earth's blue
        /// sky, another mix tints the sky and its light.
        air_color: [3]f32 = @splat(1),
        /// Multiplies the haze: 1 is a clear day, more is hazier.
        haze: f32 = 1,
        /// Linear RGB of the ground below the horizon.
        ground_color: [3]f32 = @splat(0.3),
    };

    /// An equirectangular image from the `skies` folder.
    pub const Image = extern struct {
        /// The file's name without `.hdr`, padded with zeros; see `imageName`.
        name: [image_name_size_max]u8 = @splat(0),
        /// Linear RGB multiplier.
        tint: [3]f32 = @splat(1),
        /// How much it covers what is behind it, 0 to 1.
        opacity: f32 = 1,
        /// Turns the image, degrees: yaw about up, then pitch, then roll,
        /// as the engine's `Sky.rotationOf`.
        yaw_degrees: f32 = 0,
        pitch_degrees: f32 = 0,
        roll_degrees: f32 = 0,
        /// 1 to draw it from mip levels (no shimmer where it is drawn
        /// small), 0 for the full-size image always.
        mipmaps: u32 = 1,
        /// 1 to take the image's own sun out of it, for a sun layer that
        /// follows it, so its light is not counted twice; 0 keeps it.
        remove_sun: u32 = 0,

        /// `name` up to its padding.
        pub fn imageName(image: *const Image) []const u8 {
            return std.mem.sliceTo(&image.name, 0);
        }
    };

    /// A sun: a disc in the sky and a light on the world.
    pub const Sun = extern struct {
        /// Toward the sun; any length above `direction_length_min`, as the
        /// client normalises it. Below the horizon an atmosphere hides it.
        direction: Vec3 = .{ .x = 0.45, .y = 0.8, .z = -0.35 },
        /// Linear RGB of the sun before the layers in front of it.
        color: [3]f32 = @splat(1),
        /// The sun's irradiance before the layers in front of it, W/m^2 as
        /// a Blender Sun's strength: 3 to 5 is daylight.
        strength: f32 = 3,
        /// The disc's size, degrees (the real sun's is about 0.53).
        angular_diameter_degrees: f32 = 0.53,
        /// 1 to take direction, light, and size from the sun found in the
        /// nearest image layer behind it (turned with it), when that image
        /// has one; 0 uses its own.
        follow_image: u32 = 0,
        /// 1 to have it light and shadow the whole map live, the costly part
        /// of a sun; 0 for no shadows. Does nothing on a map with a sun in
        /// its lightmap, which would light it twice.
        casts_shadows: u32 = 0,
    };

    /// The longest image name, bytes.
    pub const image_name_size_max = 64;

    comptime {
        // Every field is 32 bits or bytes in whole words, so the type has no
        // padding and travels as its bytes.
        std.debug.assert(@sizeOf(Layer) == 4 + 7 * 4 + (image_name_size_max + 9 * 4) + 10 * 4);
        std.debug.assert(@sizeOf(Sky) == layers_max * @sizeOf(Layer) + 4);
    }

    fn defaultLayers() [layers_max]Layer {
        var layers: [layers_max]Layer = @splat(.{});
        layers[0] = .ofAtmosphere(.{});
        layers[1] = .ofSun(.{});
        return layers;
    }

    /// A sky of `layers`, at most `layers_max`.
    pub fn of(layers: []const Layer) Sky {
        std.debug.assert(layers.len <= layers_max);
        var sky: Sky = .{ .layers = @splat(.{}), .layer_count = @intCast(layers.len) };
        @memcpy(sky.layers[0..layers.len], layers);
        return sky;
    }

    /// The layers drawn, farthest first.
    pub fn active(sky: *const Sky) []const Layer {
        return sky.layers[0..@min(sky.layer_count, layers_max)];
    }

    /// The sky `map` was lit for: the atmosphere, with the map's haze and
    /// ground, under its sun from its dynamic directional light, casting
    /// shadows, or else its first directional light (the default sun when it
    /// has none).
    pub fn fromMap(map: format.Map) Sky {
        var atmosphere: Atmosphere = .{};
        if (map.skies.len > 0) {
            atmosphere.haze = map.skies[0].haze;
            atmosphere.ground_color = map.skies[0].ground_albedo;
        }
        var sun: Sun = .{};
        if (sunOf(map)) |light| {
            sun.direction = light.direction.scale(-1);
            sun.color = light.color;
            sun.strength = light.intensity;
            sun.casts_shadows = @intFromBool(light.mode == .dynamic);
        }
        return .of(&.{ .ofAtmosphere(atmosphere), .ofSun(sun) });
    }

    /// Toward the brightest sun over the horizon, as long as it is bright: 1 is
    /// daylight, and there is no more.
    pub fn sunshine(sky: *const Sky) Vec3 {
        var brightest: Vec3 = .zero;
        for (sky.active()) |*layer| {
            if (layer.kind != .sun or layer.sun.direction.y <= 0) continue;
            const bright = @min(layer.sun.strength * std.mem.max(f32, &layer.sun.color) / daylight, 1);
            if (bright > brightest.length()) brightest = layer.sun.direction.normalized().scale(bright);
        }
        return brightest;
    }

    /// W/m^2.
    const daylight = 3;

    /// The directional light of `map` its sky's sun is: the first dynamic
    /// one, or else the first; null without any.
    pub fn sunOf(map: format.Map) ?format.Light {
        var first: ?format.Light = null;
        for (map.lights) |light| {
            if (light.kind != .directional) continue;
            if (light.mode == .dynamic) return light;
            if (first == null) first = light;
        }
        return first;
    }

    /// Whether `name` can name an image: 1 to `image_name_size_max` letters,
    /// digits, `_`, `-`, and `.`, not starting with `.`, so it stays a file
    /// name inside the `skies` folder.
    pub fn isImageName(name: []const u8) bool {
        if (name.len == 0 or name.len > image_name_size_max or name[0] == '.') return false;
        for (name) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.') return false;
        }
        return true;
    }

    /// `name` padded for `Image.name`; `isImageName` must hold.
    pub fn paddedImageName(name: []const u8) [image_name_size_max]u8 {
        std.debug.assert(isImageName(name));
        var padded: [image_name_size_max]u8 = @splat(0);
        @memcpy(padded[0..name.len], name);
        return padded;
    }

    /// Fails for a sky a client could not draw: too many layers, an unknown
    /// kind, a second atmosphere, a bad image name, or a value that is not
    /// finite, negative, or past its limit.
    pub fn validate(sky: Sky) Error!void {
        if (sky.layer_count > layers_max) return error.InvalidSky;
        var atmospheres: usize = 0;
        for (sky.active()) |layer| switch (layer.kind) {
            .none => {},
            .atmosphere => {
                atmospheres += 1;
                try validateAtmosphere(layer.atmosphere);
            },
            .image => try validateImage(layer.image),
            .sun => try validateSun(layer.sun),
            _ => return error.InvalidSky,
        };
        if (atmospheres > 1) return error.InvalidSky;
    }

    fn validateAtmosphere(atmosphere: Atmosphere) Error!void {
        try inRange(atmosphere.haze, scale_max);
        for (atmosphere.air_color) |c| try inRange(c, scale_max);
        for (atmosphere.ground_color) |c| try inRange(c, 1);
    }

    fn validateImage(image: Image) Error!void {
        const name = image.imageName();
        if (!isImageName(name)) return error.InvalidSky;
        for (image.name[name.len..]) |c| if (c != 0) return error.InvalidSky;
        for (image.tint) |c| try inRange(c, scale_max);
        try inRange(image.opacity, 1);
        for ([_]f32{ image.yaw_degrees, image.pitch_degrees, image.roll_degrees }) |angle| try inRange(@abs(angle), rotation_degrees_max);
        if (image.mipmaps > 1 or image.remove_sun > 1) return error.InvalidSky;
    }

    fn validateSun(sun: Sun) Error!void {
        const length = sun.direction.length();
        if (!(length >= direction_length_min) or !std.math.isFinite(length)) return error.InvalidSky;
        try inRange(sun.strength, sun_strength_max);
        for (sun.color) |c| try inRange(c, scale_max);
        if (!(sun.angular_diameter_degrees > 0)) return error.InvalidSky;
        try inRange(sun.angular_diameter_degrees, sun_angular_diameter_max);
        if (sun.follow_image > 1 or sun.casts_shadows > 1) return error.InvalidSky;
    }

    fn inRange(value: f32, max: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= max)) return error.InvalidSky;
    }
};

const testing = std.testing;

test "a map's sky is the atmosphere under the sun of its first directional light" {
    const map: format.Map = .{
        .lights = &.{
            .{ .kind = .point, .intensity = 9 },
            .{ .kind = .directional, .direction = .{ .x = 0, .y = -1, .z = 0 }, .color = .{ 1, 0.5, 0.25 }, .intensity = 4 },
        },
        .skies = &.{.{ .haze = 2, .ground_albedo = .{ 0.1, 0.2, 0.3 } }},
    };
    const sky: Sky = .fromMap(map);
    try testing.expectEqual(2, sky.layer_count);
    const atmosphere = sky.layers[0].atmosphere;
    const sun = sky.layers[1].sun;
    try testing.expectEqual(Sky.Kind.atmosphere, sky.layers[0].kind);
    try testing.expectEqual(Vec3{ .x = 0, .y = 1, .z = 0 }, sun.direction);
    try testing.expectEqual(4, sun.strength);
    try testing.expectEqual([3]f32{ 1, 0.5, 0.25 }, sun.color);
    try testing.expectEqual(2, atmosphere.haze);
    try testing.expectEqual(0.2, atmosphere.ground_color[1]);
}

test "a map's sun casts shadows when it is dynamic, which goes before a baked one" {
    const baked: format.Light = .{ .kind = .directional, .direction = .{ .x = 0, .y = -1, .z = 0 }, .intensity = 4 };
    const dynamic: format.Light = .{ .kind = .directional, .mode = .dynamic, .direction = .{ .x = -1, .y = 0, .z = 0 }, .intensity = 2 };
    const lamp: format.Light = .{ .kind = .point, .mode = .dynamic, .intensity = 9 };
    for ([_][]const format.Light{ &.{ lamp, baked }, &.{ lamp, dynamic }, &.{ baked, dynamic }, &.{lamp} }, [_]u32{ 0, 1, 1, 0 }, [_]f32{ 4, 2, 2, 3 }) |lights, casts_shadows, strength| {
        const sky: Sky = .fromMap(.{ .lights = lights });
        const sun = sky.layers[1].sun;
        try testing.expectEqual(casts_shadows, sun.casts_shadows);
        try testing.expectEqual(strength, sun.strength);
    }
}

test "a sun's flags past 1 are refused" {
    try (Sky.of(&.{.ofSun(.{ .casts_shadows = 1, .follow_image = 1 })})).validate();
    try testing.expectError(error.InvalidSky, Sky.of(&.{.ofSun(.{ .casts_shadows = 2 })}).validate());
    try testing.expectError(error.InvalidSky, Sky.of(&.{.ofSun(.{ .follow_image = 2 })}).validate());
}

test "a sky with no sun direction, a NaN, or a negative colour is refused" {
    try (Sky{}).validate();
    var bad: Sky = .of(&.{.ofSun(.{ .direction = .zero })});
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .of(&.{.ofAtmosphere(.{ .haze = std.math.nan(f32) })});
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .of(&.{.ofAtmosphere(.{ .air_color = .{ 1, -1, 1 } })});
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .of(&.{.ofAtmosphere(.{ .ground_color = .{ 2, 0, 0 } })});
    try testing.expectError(error.InvalidSky, bad.validate());
}

test "a second atmosphere, an unknown kind, or too many layers is refused" {
    var bad: Sky = .of(&.{ .ofAtmosphere(.{}), .ofSun(.{}), .ofAtmosphere(.{}) });
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .{};
    bad.layers[1].kind = @fromBackingInt(@intCast(9));
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .{};
    bad.layer_count = Sky.layers_max + 1;
    try testing.expectError(error.InvalidSky, bad.validate());
}

test "image names stay file names inside the skies folder" {
    try testing.expect(Sky.isImageName("snow_field_4k"));
    try testing.expect(Sky.isImageName("a-b.c"));
    try testing.expect(!Sky.isImageName(""));
    try testing.expect(!Sky.isImageName("../config"));
    try testing.expect(!Sky.isImageName("a/b"));
    try testing.expect(!Sky.isImageName(".hidden"));
    const long: [Sky.image_name_size_max + 1]u8 = @splat('a');
    try testing.expect(!Sky.isImageName(&long));

    var sky: Sky = .of(&.{.ofImage(.{ .name = Sky.paddedImageName("night") })});
    try sky.validate();
    sky.layers[0].image.name[10] = 'x';
    try testing.expectError(error.InvalidSky, sky.validate());
    sky = .of(&.{.ofImage(.{})});
    try testing.expectError(error.InvalidSky, sky.validate());
}

test "image opacity, turns, and flags past their limits are refused" {
    const name = Sky.paddedImageName("sky");
    var bad: Sky = .of(&.{.ofImage(.{ .name = name, .opacity = 1.5 })});
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .of(&.{.ofImage(.{ .name = name, .roll_degrees = -1000 })});
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .of(&.{.ofImage(.{ .name = name, .mipmaps = 2 })});
    try testing.expectError(error.InvalidSky, bad.validate());
    const turned: Sky = .of(&.{.ofImage(.{ .name = name, .yaw_degrees = -90, .pitch_degrees = 45 })});
    try turned.validate();
}
