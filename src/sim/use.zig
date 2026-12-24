//! What a player's use sets going.

const std = @import("std");
const CollisionWorld = @import("physics").CollisionWorld;
const Movers = @import("Movers.zig");
const Vec3 = @import("core").math.Vec3;
const riding = @import("movement/riding.zig");

/// The mover a use sets off from `eye` with `reach` the way and as far as the
/// player can: the one looked at, or else the one of `ground_mover` underfoot.
/// Null when neither would start. Needs the movers placed.
pub fn target(collision: *const CollisionWorld, movers: *const Movers, eye: Vec3, reach: Vec3, ground_mover: u16) ?usize {
    if (collision.castRay(eye, reach)) |hit| {
        if (hit.body) |body| {
            if (body.index() < movers.states.len and movers.canActivate(body.index())) return body.index();
        }
    }
    const underfoot = riding.moverIndex(movers, ground_mover) orelse return null;
    return if (movers.canActivate(underfoot)) underfoot else null;
}
