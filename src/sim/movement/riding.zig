//! What movers do to a player before the player's own move: carrying the
//! one standing on them and pushing whoever is in their way.

const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const Movers = @import("../Movers.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;

const BodyId = CollisionWorld.BodyId;

/// Most movers that can push one player on one tick; farther ones in a
/// crowd of them are skipped.
const pushers_max = 8;

/// `ground_mover`'s value for standing on `body`.
pub fn moverSlot(body: ?BodyId) u16 {
    return if (body) |id| id.index() + 1 else 0;
}

/// The index of the mover in `slot` (as `ground_mover`), or null for none or,
/// from a server with another map, one that does not exist here.
pub fn moverIndex(movers: *const Movers, slot: u16) ?usize {
    if (slot == 0 or slot > movers.states.len) return null;
    return slot - 1;
}

/// The result of `ride`.
pub const Ride = struct {
    /// The feet, m.
    position: Vec3,
    /// A mover that would end up inside the player, if any.
    crushed_by: ?BodyId,
};

/// Where movers take `box` at `state`'s feet over `tick`, with the movers
/// placed for the end of it: the one underfoot carries the box along, and
/// any other coming at it pushes it. Walls stop both, which crushes it.
/// `carry_multiplier` is `MovementParams.mover_carry_multiplier`.
/// The same answer on server and client, so it is predicted exactly.
pub fn ride(collision: *const CollisionWorld, movers: *const Movers, box: CollisionWorld.Box, state: PlayerState, tick: u32, carry_multiplier: f32) Ride {
    var position = state.position;
    var crushed_by: ?BodyId = null;
    if (moverIndex(movers, state.ground_mover)) |index| {
        const id: BodyId = @fromBackingInt(@intCast(index));
        const carried = movers.carried(index, tick, position, carry_multiplier);
        position = collision.moveBoxIgnoring(box, state.position, carried, .zero, 0, id).position;
        // A wall of the mover's own, sliding along faster than its rider, takes them with it.
        if (collision.overlapsBody(id, box, position))
            position = collision.moveBoxIgnoring(box, state.position, movers.displacement(index, tick, state.position), .zero, 0, id).position;
        if (collision.overlapsBody(id, box, position)) crushed_by = id;
    }
    var nearby: [pushers_max]BodyId = undefined;
    for (collision.bodiesNear(box, position, movers.step_distance_max, &nearby)) |id| {
        if (moverSlot(id) == state.ground_mover or !movers.states[id.index()].running) continue;
        const travel = fastestCorner(movers, id.index(), tick, box, position);
        // Slower than one box width a tick, it cannot be past the box, so one that is not in it did not reach it.
        // A door turning away would otherwise seem to push, as not all of it goes as far as its fastest corner.
        const width = 2 * @min(box.half_extents.x, box.half_extents.y, box.half_extents.z);
        if (travel.length() < width and !collision.overlapsBody(id, box, position)) continue;
        // Sweeping back along the mover's motion finds where it first reached the box.
        const hit = collision.castBoxAtBody(id, box, position.add(travel), travel.neg()) orelse continue;
        const push = travel.scale(1 - hit.fraction);
        position = collision.moveBoxIgnoring(box, position, push, .zero, 0, id).position;
        if (collision.overlapsBody(id, box, position)) crushed_by = id;
    }
    return .{ .position = position, .crushed_by = crushed_by };
}

/// How far mover `index` carries the corner of `box` at `position` it moves
/// most: a turning mover goes faster the farther out it touches the box.
fn fastestCorner(movers: *const Movers, index: usize, tick: u32, box: CollisionWorld.Box, position: Vec3) Vec3 {
    const center = position.add(box.center);
    const half = box.half_extents;
    var fastest: Vec3 = .zero;
    for (0..8) |i| {
        const corner = center.add(.{
            .x = if (i & 1 == 0) -half.x else half.x,
            .y = if (i & 2 == 0) -half.y else half.y,
            .z = if (i & 4 == 0) -half.z else half.z,
        });
        const travel = movers.displacement(index, tick, corner);
        if (travel.lengthSq() > fastest.lengthSq()) fastest = travel;
    }
    return fastest;
}

/// The velocity the mover in `slot` (as `ground_mover`) gives who stands on it
/// at `point` over `tick`, m/s; zero for none. `carry_multiplier` as for `ride`.
pub fn carriedVelocity(movers: *const Movers, slot: u16, point: Vec3, tick: u32, tick_seconds: f32, carry_multiplier: f32) Vec3 {
    const index = moverIndex(movers, slot) orelse return .zero;
    return movers.carried(index, tick, point, carry_multiplier).scale(1 / tick_seconds);
}
