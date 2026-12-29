//! What the player just threw by hand, from the moment it leaves until the
//! server's own body has caught up with it, so that it never vanishes between
//! the two. Clients see bodies a little in the past, so that one starts behind.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const physics = @import("physics");
const sim = @import("sim");

const Entity = sim.Entity;
const Pose = core.math.Pose;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;

/// Plain data. Main thread only.
pub const ThrownFlights = @This();

/// How long the server's body is waited for, s, and how long this one then takes to become it.
const wait_seconds = 1.5;
const join_seconds = 0.35;
/// How near the way flown so far the server's body has to show up, m.
const join_distance = 1;
/// How far before a wall it stops, m.
const wall_margin = 0.04;
const flights_max = 4;
const others_max = 64;

const Flight = struct {
    kind: u8,
    pose: Pose,
    velocity: Vec3,
    spin: Vec3,
    seconds: f32 = 0,
    /// Bodies of its kind there were already, none of which is it.
    others: [others_max]Entity = undefined,
    others_count: usize = 0,
    joined: ?Joined = null,

    const Joined = struct {
        entity: Entity,
        /// How far ahead of the server's body it was, and how it was turned from there.
        ahead: Vec3,
        turned: Quat,
        seconds: f32 = 0,
    };

    fn isOther(flight: *const Flight, entity: Entity) bool {
        for (flight.others[0..flight.others_count]) |other| if (std.meta.eql(other, entity)) return true;
        return false;
    }
};

flights: [flights_max]?Flight = @splat(null),

/// Has a body of the kind at `kind` leave from `pose` at `velocity`, m/s, the player's own movement included.
pub fn begin(flights: *ThrownFlights, interpolation: *const netcode.Interpolation, kind: u8, pose: Pose, velocity: Vec3, spin: Vec3) void {
    var flight: Flight = .{ .kind = kind, .pose = pose, .velocity = velocity, .spin = spin };
    for (interpolation.entities()) |entry| {
        const body = entry.components.body orelse continue;
        if (body.kind != kind or flight.others_count == others_max) continue;
        flight.others[flight.others_count] = entry.entity;
        flight.others_count += 1;
    }
    var slot = &flights.flights[0];
    for (&flights.flights) |*other| {
        if (other.* == null) {
            slot = other;
            break;
        }
        if (other.*.?.seconds > slot.*.?.seconds) slot = other;
    }
    slot.* = flight;
}

/// Moves each on by `seconds`, falling at `gravity`, m/s^2, and finds the server's bodies for them. Call once a
/// frame, before anything is drawn.
pub fn update(flights: *ThrownFlights, interpolation: *const netcode.Interpolation, collision: *const physics.CollisionWorld, gravity: f32, seconds: f32) void {
    for (&flights.flights) |*slot| {
        const flight = if (slot.*) |*flight| flight else continue;
        flight.seconds += seconds;
        if (flight.joined) |*joined| {
            joined.seconds += seconds;
            if (joined.seconds >= join_seconds) slot.* = null;
            continue;
        }
        advance(flight, collision, gravity, seconds);
        flights.join(flight, interpolation);
        if (flight.joined == null and flight.seconds > wait_seconds) slot.* = null;
    }
}

/// Those the server's bodies do not show yet, for `next` to give one by one.
pub fn waiting(flights: *const ThrownFlights) Waiting {
    return .{ .flights = flights };
}

pub const Waiting = struct {
    flights: *const ThrownFlights,
    i: usize = 0,

    pub fn next(it: *Waiting) ?sim.BodyState {
        while (it.i < flights_max) {
            it.i += 1;
            const flight = if (it.flights.flights[it.i - 1]) |*flight| flight else continue;
            if (flight.joined == null) return .{ .kind = flight.kind, .position = flight.pose.position, .rotation = flight.pose.rotation, .velocity = flight.velocity };
        }
        return null;
    }
};

/// Where to draw the server's body `entity`, which is at `pose`.
pub fn placeOf(flights: *const ThrownFlights, entity: Entity, pose: Pose) Pose {
    for (&flights.flights) |*slot| {
        const joined = if (slot.*) |*flight| flight.joined orelse continue else continue;
        if (!std.meta.eql(joined.entity, entity)) continue;
        const done = std.math.clamp(joined.seconds / join_seconds, 0, 1);
        const left = 1 - done * done * (3 - 2 * done);
        return .{
            .position = pose.position.add(joined.ahead.scale(left)),
            .rotation = pose.rotation.normalized().mul(Quat.identity.slerp(joined.turned, left)).normalized(),
        };
    }
    return pose;
}

fn advance(flight: *Flight, collision: *const physics.CollisionWorld, gravity: f32, seconds: f32) void {
    const velocity = flight.velocity.sub(.{ .x = 0, .y = gravity * seconds, .z = 0 });
    const way = flight.velocity.add(velocity).scale(seconds / 2);
    if (collision.castRay(flight.pose.position, way)) |hit| {
        // How it bounces is the server's to say, which is about to.
        flight.pose.position = flight.pose.position.add(way.scale(hit.fraction)).add(hit.normal.scale(wall_margin));
        flight.velocity = .zero;
        flight.spin = .zero;
        return;
    }
    flight.velocity = velocity;
    flight.pose.position = flight.pose.position.add(way);
    const turns = flight.spin.length();
    if (turns > 0) flight.pose.rotation = flight.pose.rotation.mul(.fromAxisAngle(flight.spin, turns * seconds)).normalized();
}

fn join(flights: *const ThrownFlights, flight: *Flight, interpolation: *const netcode.Interpolation) void {
    for (interpolation.entities()) |entry| {
        if (entry.components.body == null or flight.isOther(entry.entity) or flights.isJoined(entry.entity)) continue;
        const body = (interpolation.sample(entry.entity) orelse continue).body orelse continue;
        if (body.kind != flight.kind) continue;
        const ahead = flight.pose.position.sub(body.position);
        const flown = flight.velocity.length() * flight.seconds;
        if (ahead.length() > join_distance + flown) continue;
        flight.joined = .{ .entity = entry.entity, .ahead = ahead, .turned = body.rotation.normalized().conjugate().mul(flight.pose.rotation).normalized() };
        return;
    }
}

fn isJoined(flights: *const ThrownFlights, entity: Entity) bool {
    for (&flights.flights) |*slot| {
        const joined = if (slot.*) |*flight| flight.joined orelse continue else continue;
        if (std.meta.eql(joined.entity, entity)) return true;
    }
    return false;
}

const testing = std.testing;

test "what was thrown flies on by itself, stops at a wall, and passes over to the server's body without a jump" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ .{ .x = -9, .y = -9, .z = 3 }, .{ .x = 9, .y = -9, .z = 3 }, .{ .x = 0, .y = 9, .z = 3 } }, &.{ .{ 0, 2, 1 }, .{ 0, 1, 2 } });
    var flight: Flight = .{ .kind = 1, .pose = .{ .position = .{ .x = 0, .y = 1, .z = 0 } }, .velocity = .{ .x = 0, .y = 5, .z = 4 }, .spin = .{ .x = 3, .y = 0, .z = 0 } };
    for (0..36) |_| advance(&flight, &collision, 20, 1.0 / 72.0);
    // Half a second: up 2.5 m and down as far.
    try testing.expectApproxEqAbs(1, flight.pose.position.y, 1e-3);
    try testing.expectApproxEqAbs(2, flight.pose.position.z, 1e-3);
    try testing.expect(@abs(flight.pose.rotation.x) > 0.5);

    var flights: ThrownFlights = .{};
    const body: Pose = .{ .position = .{ .x = 0, .y = 1.5, .z = 1.4 }, .rotation = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 1) };
    flight.joined = .{ .entity = std.mem.zeroes(Entity), .ahead = flight.pose.position.sub(body.position), .turned = body.rotation.conjugate().mul(flight.pose.rotation).normalized() };
    const entity = flight.joined.?.entity;
    flights.flights[2] = flight;
    const at_first = flights.placeOf(entity, body);
    try testing.expectApproxEqAbs(0, at_first.position.sub(flight.pose.position).length(), 1e-4);
    const ahead: Vec3 = .{ .x = 0, .y = 0.6, .z = 0.8 };
    try testing.expectApproxEqAbs(0, at_first.rotation.rotate(ahead).sub(flight.pose.rotation.rotate(ahead)).length(), 1e-3);
    flights.flights[2].?.joined.?.seconds = join_seconds;
    try testing.expectApproxEqAbs(0, flights.placeOf(entity, body).position.sub(body.position).length(), 1e-4);

    for (0..72) |_| advance(&flight, &collision, 20, 1.0 / 72.0);
    try testing.expect(flight.pose.position.z < 3 and flight.pose.position.z > 2.8);
}
