//! Physics layer: collision queries and rigid bodies over Box3D. Box3D
//! types never leave this layer.

const std = @import("std");
const box3d = @import("box3d");

test "Box3D bindings compile on this Zig version" {
    // A full binding is far past the default comptime branch quota.
    @setEvalBranchQuota(100_000);
    std.testing.refAllDecls(box3d);
}
