//! Hands the simulation's events to script handlers: each `sim.events.Event`
//! becomes the `host_api.Event` of the same name, with its fields as the
//! handler's arguments in the order `doc/HOST_API.md` lists them.

const std = @import("std");
const sim = @import("sim");
const Host = @import("Host.zig");
const host_api = @import("host_api.zig");

/// The most arguments any simulation event passes.
const args_max = 4;

/// Calls every handler of `event`'s kind with its arguments.
pub fn dispatch(host: *Host, event: sim.events.Event) void {
    var buffer: [args_max]host_api.Value = undefined;
    switch (event) {
        // Scripts know weapons by name.
        .weapon_dropped => |dropped| {
            const definition = host.world().weapons.get(dropped.weapon) orelse return;
            host.dispatch(.weapon_dropped, &.{
                .{ .integer = dropped.player },
                .{ .string = sim.WeaponDefinition.text(&definition.name) },
                .{ .integer = dropped.magazine },
                .{ .integer = dropped.reserve },
            });
        },
        inline else => |fields, tag| host.dispatch(@field(host_api.Event, @tagName(tag)), argsOf(fields, &buffer)),
    }
}

/// The fields of `fields`, in declaration order, as `Value`s in `buffer`.
fn argsOf(fields: anytype, buffer: *[args_max]host_api.Value) []const host_api.Value {
    const names = @typeInfo(@TypeOf(fields)).@"struct".field_names;
    comptime std.debug.assert(names.len <= args_max);
    inline for (names, 0..) |name, i| buffer[i] = valueOf(@field(fields, name));
    return buffer[0..names.len];
}

fn valueOf(field: anytype) host_api.Value {
    return switch (@TypeOf(field)) {
        sim.Entity => .{ .entity = field },
        sim.PlayerId => .{ .integer = field },
        i32, u32 => .{ .integer = field },
        bool => .{ .boolean = field },
        else => @compileError("no host value for " ++ @typeName(@TypeOf(field))),
    };
}

comptime {
    for (@typeInfo(sim.events.Event).@"union".field_names) |name| {
        if (!@hasField(host_api.Event, name)) @compileError("sim event " ++ name ++ " has no host_api.Event");
    }
}

test "a join passes the slot as an integer, then the entity" {
    var buffer: [args_max]host_api.Value = undefined;
    const entity: sim.Entity = .{ .index = 4, .generation = 7 };
    const args = argsOf(@as(@FieldType(sim.events.Event, "player_joined"), .{ .player = 3, .entity = entity }), &buffer);
    try std.testing.expectEqual(2, args.len);
    try std.testing.expectEqual(3, args[0].integer);
    try std.testing.expectEqual(entity, args[1].entity);
}
