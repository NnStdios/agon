//! The reliable messages a server sends after the `Welcome`. Each
//! starts with a `Kind` byte; the rest depends on the kind.

const std = @import("std");
const sim = @import("sim");
const movement_wire = @import("movement_wire.zig");
const print_wire = @import("print_wire.zig");

pub const Kind = enum(u8) {
    movement = 1,
    weapon = 2,
    body = 3,
    sky = 4,
    ground_fog = 5,
    weather = 6,
    snow = 7,
    snow_prints = 8,
    infinite_ammo = 9,
    effect = 10,
    _,
};

pub const Message = union(enum) {
    /// The server's movement rules changed; predict with these from now on.
    movement: sim.MovementParams,
    /// One of the server's weapons, sent to each client as it joins.
    weapon: Weapon,

    /// One of the server's kinds of physics body, sent to each client as it joins.
    body: Body,
    /// The sky, sent to each client as it joins and to all when it changes.
    sky: sim.Sky,
    /// Whether the client may draw the map's ground fog, sent to each client
    /// as it joins and to all when it changes.
    ground_fog: bool,
    /// What of the weapons' rounds never runs out, sent to each client as it
    /// joins and to all when it changes; predict with it.
    infinite_ammo: sim.WeaponSet.InfiniteAmmo,
    /// The weather, sent to each client as it joins and to all when it changes.
    weather: sim.Weather,
    /// The snow on the ground, sent to each client as it joins and to all
    /// when it has changed enough to be seen.
    snow: sim.SnowCover,
    /// Prints in the snow that the client can see now, sent as they are made or come into sight.
    snow_prints: SnowPrints,
    /// A particle effect to show now.
    effect: sim.EffectPlay,

    pub const Weapon = struct { index: u8, definition: sim.WeaponDefinition };
    pub const Body = struct { index: u8, definition: sim.BodyDefinition };

    /// Each goes in place of what was in its slot. A new `epoch` first takes all away.
    pub const SnowPrints = struct {
        epoch: u8,
        count: usize = 0,
        items: [count_max]Item = undefined,

        pub const count_max = 24;
        /// `fresh` is one just made, not one from before that the client sees only now.
        pub const Item = struct { slot: sim.SnowPrints.Slot, print: sim.SnowPrint, fresh: bool = false };
    };
};

const weapon_size = 1 + @sizeOf(sim.WeaponDefinition);
const body_size = 1 + @sizeOf(sim.BodyDefinition);
const sky_size = @sizeOf(sim.Sky);
const weather_size = @sizeOf(sim.Weather);
const snow_size = @sizeOf(sim.SnowCover);
const effect_size = @sizeOf(sim.EffectPlay);
const snow_print_size = @sizeOf(sim.SnowPrints.Slot) + print_wire.size;
/// In a slot, which are fewer.
const fresh_bit = 1 << 15;

comptime {
    std.debug.assert(sim.SnowPrints.count_max <= fresh_bit);
}

/// Largest encoded message, bytes.
pub const size_max = 1 + @max(movement_wire.size, weapon_size, body_size, sky_size, weather_size, snow_size, effect_size, 1 + snow_print_size * Message.SnowPrints.count_max);

pub const DecodeError = error{
    /// An unknown kind, a wrong length, or a value `movement_wire` refuses; drop the server.
    Malformed,
};

/// Returns a prefix of `out`.
pub fn encode(message: Message, out: *[size_max]u8) []u8 {
    switch (message) {
        .movement => |params| {
            out[0] = @backingInt(Kind.movement);
            movement_wire.write(params, out[1..][0..movement_wire.size]);
            return out[0 .. 1 + movement_wire.size];
        },
        .weapon => |weapon| {
            out[0] = @backingInt(Kind.weapon);
            out[1] = weapon.index;
            @memcpy(out[2..][0..@sizeOf(sim.WeaponDefinition)], std.mem.asBytes(&weapon.definition));
            return out[0 .. 1 + weapon_size];
        },
        .body => |body| {
            out[0] = @backingInt(Kind.body);
            out[1] = body.index;
            @memcpy(out[2..][0..@sizeOf(sim.BodyDefinition)], std.mem.asBytes(&body.definition));
            return out[0 .. 1 + body_size];
        },
        .sky => |sky| {
            out[0] = @backingInt(Kind.sky);
            @memcpy(out[1..][0..sky_size], std.mem.asBytes(&sky));
            return out[0 .. 1 + sky_size];
        },
        .ground_fog => |allowed| {
            out[0] = @backingInt(Kind.ground_fog);
            out[1] = @intFromBool(allowed);
            return out[0..2];
        },
        .infinite_ammo => |infinite_ammo| {
            out[0] = @backingInt(Kind.infinite_ammo);
            out[1] = @backingInt(infinite_ammo);
            return out[0..2];
        },
        .weather => |weather| {
            out[0] = @backingInt(Kind.weather);
            @memcpy(out[1..][0..weather_size], std.mem.asBytes(&weather));
            return out[0 .. 1 + weather_size];
        },
        .snow => |snow| {
            out[0] = @backingInt(Kind.snow);
            @memcpy(out[1..][0..snow_size], std.mem.asBytes(&snow));
            return out[0 .. 1 + snow_size];
        },
        .snow_prints => |prints| {
            out[0] = @backingInt(Kind.snow_prints);
            out[1] = prints.epoch;
            for (prints.items[0..prints.count], 0..) |item, i| {
                const at = out[2 + i * snow_print_size ..][0..snow_print_size];
                std.mem.writeInt(sim.SnowPrints.Slot, at[0..2], if (item.fresh) item.slot | fresh_bit else item.slot, .little);
                print_wire.write(&item.print, at[2..]);
            }
            return out[0 .. 2 + prints.count * snow_print_size];
        },
        .effect => |effect| {
            out[0] = @backingInt(Kind.effect);
            @memcpy(out[1..][0..effect_size], std.mem.asBytes(&effect));
            return out[0 .. 1 + effect_size];
        },
    }
}

pub fn decode(bytes: []const u8) DecodeError!Message {
    if (bytes.len == 0) return error.Malformed;
    const kind: Kind = @fromBackingInt(bytes[0]);
    switch (kind) {
        .movement => {
            if (bytes.len != 1 + movement_wire.size) return error.Malformed;
            return .{ .movement = try movement_wire.read(bytes[1..][0..movement_wire.size]) };
        },
        .weapon => {
            if (bytes.len != 1 + weapon_size or bytes[1] >= sim.WeaponSet.count_max) return error.Malformed;
            const definition = std.mem.bytesToValue(sim.WeaponDefinition, bytes[2..]);
            definition.validate() catch return error.Malformed;
            return .{ .weapon = .{ .index = bytes[1], .definition = definition } };
        },
        .body => {
            if (bytes.len != 1 + body_size or bytes[1] >= sim.BodySet.count_max) return error.Malformed;
            const definition = std.mem.bytesToValue(sim.BodyDefinition, bytes[2..]);
            definition.validate() catch return error.Malformed;
            return .{ .body = .{ .index = bytes[1], .definition = definition } };
        },
        .sky => {
            if (bytes.len != 1 + sky_size) return error.Malformed;
            const sky = std.mem.bytesToValue(sim.Sky, bytes[1..]);
            sky.validate() catch return error.Malformed;
            return .{ .sky = sky };
        },
        .ground_fog => {
            if (bytes.len != 2 or bytes[1] > 1) return error.Malformed;
            return .{ .ground_fog = bytes[1] == 1 };
        },
        .infinite_ammo => {
            if (bytes.len != 2) return error.Malformed;
            return .{ .infinite_ammo = std.enums.fromInt(sim.WeaponSet.InfiniteAmmo, bytes[1]) orelse return error.Malformed };
        },
        .weather => {
            if (bytes.len != 1 + weather_size) return error.Malformed;
            const weather = std.mem.bytesToValue(sim.Weather, bytes[1..]);
            weather.validate() catch return error.Malformed;
            return .{ .weather = weather };
        },
        .snow => {
            if (bytes.len != 1 + snow_size) return error.Malformed;
            const snow = std.mem.bytesToValue(sim.SnowCover, bytes[1..]);
            snow.validate() catch return error.Malformed;
            return .{ .snow = snow };
        },
        .snow_prints => {
            if (bytes.len < 2 or (bytes.len - 2) % snow_print_size != 0) return error.Malformed;
            var prints: Message.SnowPrints = .{ .epoch = bytes[1], .count = (bytes.len - 2) / snow_print_size };
            if (prints.count > prints.items.len) return error.Malformed;
            for (prints.items[0..prints.count], 0..) |*item, i| {
                const at = bytes[2 + i * snow_print_size ..][0..snow_print_size];
                const slot = std.mem.readInt(sim.SnowPrints.Slot, at[0..2], .little);
                item.* = .{ .slot = slot & ~@as(sim.SnowPrints.Slot, fresh_bit), .fresh = slot & fresh_bit != 0, .print = print_wire.read(at[2..]) catch return error.Malformed };
                if (item.slot >= sim.SnowPrints.count_max) return error.Malformed;
            }
            return .{ .snow_prints = prints };
        },
        .effect => {
            if (bytes.len != 1 + effect_size) return error.Malformed;
            const effect = std.mem.bytesToValue(sim.EffectPlay, bytes[1..]);
            effect.validate() catch return error.Malformed;
            return .{ .effect = effect };
        },
        _ => return error.Malformed,
    }
}

const testing = std.testing;

test "a movement message survives encoding and decoding" {
    var buffer: [size_max]u8 = undefined;
    const params: sim.MovementParams = .{ .gravity = 12, .auto_bunnyhop = true };
    const decoded = try decode(encode(.{ .movement = params }, &buffer));
    try testing.expectEqual(params, decoded.movement);
}

test "an effect survives encoding and decoding, and a bad one is refused" {
    var buffer: [size_max]u8 = undefined;
    var effect: sim.EffectPlay = try .init("/effects/burst.zon", .{ .x = 1, .y = -2, .z = 3 });
    const decoded = (try decode(encode(.{ .effect = effect }, &buffer))).effect;
    try testing.expectEqualStrings("/effects/burst.zon", decoded.pathText());
    try testing.expectEqual(effect.position, decoded.position);
    effect.path = @splat('x');
    try testing.expectError(error.Malformed, decode(encode(.{ .effect = effect }, &buffer)));
    effect = try .init("/a", .zero);
    effect.position.y = std.math.nan(f32);
    try testing.expectError(error.Malformed, decode(encode(.{ .effect = effect }, &buffer)));
}

test "an empty, unknown, cut-short, or overlong message is refused" {
    var buffer: [size_max + 1]u8 = @splat(0);
    const bytes = encode(.{ .movement = .{} }, buffer[0..size_max]);
    for (0..bytes.len) |len| try testing.expectError(error.Malformed, decode(bytes[0..len]));
    try testing.expectError(error.Malformed, decode(buffer[0 .. size_max + 1]));
    buffer[0] = 99;
    try testing.expectError(error.Malformed, decode(buffer[0..size_max]));
}

test "a body message survives encoding and decoding, and a bad kind is refused" {
    var buffer: [size_max]u8 = undefined;
    var definition: sim.BodyDefinition = .{ .stats = .{ .radius_metres = 0.04, .bounce = 0.5 } };
    @memcpy(definition.name[0..7], "grenade");
    const decoded = try decode(encode(.{ .body = .{ .index = 5, .definition = definition } }, &buffer));
    try testing.expectEqual(5, decoded.body.index);
    try testing.expectEqual(definition, decoded.body.definition);

    var bad = definition;
    bad.stats.radius_metres = -1;
    try testing.expectError(error.Malformed, decode(encode(.{ .body = .{ .index = 5, .definition = bad } }, &buffer)));
    try testing.expectError(error.Malformed, decode(encode(.{ .body = .{ .index = sim.BodySet.count_max, .definition = definition } }, &buffer)));
}

test "a sky message survives encoding and decoding, and a bad sky is refused" {
    var buffer: [size_max]u8 = undefined;
    const sky: sim.Sky = .of(&.{
        .ofImage(.{ .name = sim.Sky.paddedImageName("snow_field_4k"), .yaw_degrees = 30 }),
        .ofAtmosphere(.{ .air_color = .{ 1, 0.5, 0.25 }, .haze = 3 }),
        .ofSun(.{ .strength = 1.5, .follow_image = 1, .casts_shadows = 1 }),
    });
    try testing.expectEqual(sky, (try decode(encode(.{ .sky = sky }, &buffer))).sky);
    try testing.expectError(error.Malformed, decode(encode(.{ .sky = .of(&.{.ofAtmosphere(.{ .haze = -1 })}) }, &buffer)));
    var unknown_kind = sky;
    unknown_kind.layers[1].kind = @fromBackingInt(@intCast(7));
    try testing.expectError(error.Malformed, decode(encode(.{ .sky = unknown_kind }, &buffer)));
}

test "a ground fog message survives encoding and decoding, and anything but a yes or no is refused" {
    var buffer: [size_max]u8 = undefined;
    for ([_]bool{ true, false }) |allowed| {
        try testing.expectEqual(allowed, (try decode(encode(.{ .ground_fog = allowed }, &buffer))).ground_fog);
    }
    const bytes = encode(.{ .ground_fog = true }, &buffer);
    bytes[1] = 2;
    try testing.expectError(error.Malformed, decode(bytes));
    try testing.expectError(error.Malformed, decode(bytes[0..1]));
}

test "an infinite ammo message survives encoding and decoding, and an unknown kind of it is refused" {
    var buffer: [size_max]u8 = undefined;
    for (std.enums.values(sim.WeaponSet.InfiniteAmmo)) |infinite_ammo| {
        try testing.expectEqual(infinite_ammo, (try decode(encode(.{ .infinite_ammo = infinite_ammo }, &buffer))).infinite_ammo);
    }
    const bytes = encode(.{ .infinite_ammo = .reserve }, &buffer);
    bytes[1] = 3;
    try testing.expectError(error.Malformed, decode(bytes));
    try testing.expectError(error.Malformed, decode(bytes[0..1]));
}

test "a snow message survives encoding and decoding, and snow that is no number is refused" {
    var buffer: [size_max]u8 = undefined;
    var snow: sim.SnowCover = .{ .wind = .{ .x = -2, .y = 0, .z = 1 } };
    snow.depths[3] = 0.05;
    try testing.expectEqual(snow, (try decode(encode(.{ .snow = snow }, &buffer))).snow);
    snow.depths[0] = std.math.nan(f32);
    try testing.expectError(error.Malformed, decode(encode(.{ .snow = snow }, &buffer)));
}

test "a weather message survives encoding and decoding, and a bad weather is refused" {
    var buffer: [size_max]u8 = undefined;
    const weather: sim.Weather = .{ .temperature = -8, .precipitation_amount = 0.5, .precipitation = sim.Weather.paddedPrecipitationName("snow") };
    try testing.expectEqual(weather, (try decode(encode(.{ .weather = weather }, &buffer))).weather);
    try testing.expectError(error.Malformed, decode(encode(.{ .weather = .{ .temperature = 1e6 } }, &buffer)));
}

test "prints in the snow survive encoding and decoding, and one with a bad value drops the server" {
    var buffer: [size_max]u8 = undefined;
    var prints: Message.SnowPrints = .{ .epoch = 3, .count = 2 };
    const print: sim.SnowPrint = .{ .position = .{ .x = 1, .y = 2, .z = -3 }, .half_width = 0.05, .half_length = 0.15, .share = 1, .shape = .sole };
    prints.items[0] = .{ .slot = 7, .print = print };
    prints.items[1] = .{ .slot = sim.SnowPrints.count_max - 1, .print = print };
    const decoded = (try decode(encode(.{ .snow_prints = prints }, &buffer))).snow_prints;
    try testing.expectEqual(3, decoded.epoch);
    try testing.expectEqualDeep(prints.items[0..2], decoded.items[0..decoded.count]);
    prints.items[1].print.half_length = 20;
    try testing.expectError(error.Malformed, decode(encode(.{ .snow_prints = prints }, &buffer)));
    prints.items[1] = .{ .slot = sim.SnowPrints.count_max, .print = print };
    try testing.expectError(error.Malformed, decode(encode(.{ .snow_prints = prints }, &buffer)));
}
