//! UI layer: Clay layout, the console, and HUD hosting. Clay types never
//! leave this layer.

const std = @import("std");
const zclay = @import("zclay");

test "zclay compiles on this Zig version" {
    @setEvalBranchQuota(100_000);
    std.testing.refAllDecls(zclay);
}
