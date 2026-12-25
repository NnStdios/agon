//! What a technique demo shows: the keys it presses, the speed, and each hop.

const std = @import("std");
const sim = @import("sim");
const ui = @import("ui");
const Hud = @import("Hud.zig");
const TechniqueDemo = @import("TechniqueDemo.zig");

const Kind = sim.Technique.Kind;
const Ui = ui.Ui;
const w = ui.widgets;

const z_index = 11;
/// Between the display and the side of the screen, in pixels. The middle stays free to see where the player goes.
const margin = 24;
const width = 400;
const column_width = 90;
const Key = TechniqueDemo.Key;
/// Side of a letter key, in pixels.
const key_size = 40;
const key_gap = 4;
/// Of Shift and Ctrl.
const side_key_width = 60;
const space_width = 3 * key_size + 2 * key_gap;
const wheel_width = 140;
/// The keys as they lie under the left hand, each letter right above the next, and
/// the wheel at their right. Null leaves room.
const key_rows = [_][]const Cap{
    &.{ .{ .key = null, .width = side_key_width }, .{ .key = null }, .{ .key = .forward } },
    &.{ .{ .key = .walk, .width = side_key_width }, .{ .key = .left }, .{ .key = .back }, .{ .key = .right }, .{ .key = null, .width = key_gap }, .{ .key = .jump_notch, .width = wheel_width } },
    &.{ .{ .key = .crouch, .width = side_key_width }, .{ .key = .jump, .width = space_width }, .{ .key = null, .width = key_gap }, .{ .key = .crouch_notch, .width = wheel_width } },
};

/// A key's place in its row.
const Cap = struct { key: ?Key, width: f32 = key_size };

const Text = struct {
    title: []const u8,
    /// What the player does, by hand.
    how: []const u8,
};

const texts: std.EnumArray(Kind, Text) = .init(.{
    .bunnyhop = .{ .title = "Bunnyhop", .how = "Scroll jump on each landing. In the air, D and turn right, then A and turn left. No W." },
    .ground_strafe = .{ .title = "Ground strafe (GS)", .how = "Scroll crouch on each landing, strafing as in a bunnyhop." },
    .standup_ground_strafe = .{ .title = "Standup ground strafe (SGS)", .how = "Hold Ctrl just before landing, let go on the ground, and scroll crouch right away." },
    .bunnyhop_ground_strafe = .{ .title = "Bunnyhop ground strafe (BGS)", .how = "An SGS, a jump on its landing, an SGS on that landing, and so on." },
    .long_jump = .{ .title = "Long jump (LJ)", .how = "Run with W and D while turning right, jump, strafe, and hold Ctrl at the end." },
    .count_jump = .{ .title = "Count jump (CJ)", .how = "A long jump on the landing of a crouch notch, strafing in both." },
    .crouch_jump = .{ .title = "Crouch jump", .how = "Jump, then hold Ctrl: the legs come up onto what a plain jump does not reach." },
    .soft_landing = .{ .title = "Soft landing (crouchbug)", .how = "Fall holding Ctrl and let go just before landing: it costs no speed." },
    .edgebug = .{ .title = "Edgebug", .how = "Touch the last centimetres of the ledge while moving off it: the fall stops with no landing." },
    .surf = .{ .title = "Surf", .how = "Hold the strafe key into the slope, without W, and look along it, a little down for speed." },
});

const key_names: std.EnumArray(Key, []const u8) = .init(.{
    .forward = "W",
    .left = "A",
    .back = "S",
    .right = "D",
    .walk = "Shift",
    .crouch = "Ctrl",
    .jump = "Space",
    .jump_notch = "Wheel: jump",
    .crouch_notch = "Wheel: crouch",
});

/// Declares the display for `player`. Call between `Ui.begin` and `Ui.end`.
pub fn declare(layout: *Ui, demo: *const TechniqueDemo, player: sim.PlayerState, play_multiplier: f32) void {
    if (!demo.isShown()) return;
    const theme = &layout.theme;
    const text = texts.get(demo.request.kind);
    var display = Hud.backed(layout);
    display.floating = .{ .anchor = .left_center, .offset = .{ margin, 0 }, .z_index = z_index };
    display.padding = theme.panel_padding;
    display.gap = theme.gap;
    display.width = .{ .fixed = width };
    w.box(display)({
        w.label(layout, text.title, .title);
        w.paragraph(layout, text.how);
        const pace = if (play_multiplier < 1) layout.print("{d:.0}% speed", .{play_multiplier * 100}) else "real time";
        w.label(layout, layout.print("Air acceleration {d}, {s}", .{ demo.request.air_acceleration, pace }), .body);
        w.label(layout, "R plays it again, Esc takes you back.", .dim);
        w.label(layout, "Any movement key stops it.", .dim);
        w.box(.{ .gap = key_gap })({
            for (key_rows) |caps| w.box(.{ .direction = .row, .gap = key_gap })({
                for (caps) |cap| declareCap(layout, demo, cap);
            });
        });
        const speed = std.math.hypot(player.velocity.x, player.velocity.z);
        w.label(layout, layout.print("{d:.1} m/s", .{speed}), .title);
        w.label(layout, layout.print("top {d:.1} m/s, longest hop {d:.2} m", .{ demo.hops.top_speed, demo.hops.longest }), .body);
        for (demo.hops.latest(), 0..) |hop, i| {
            const number = demo.hops.count - demo.hops.latest().len + i + 1;
            w.box(.{ .direction = .row })({
                declareCell(layout, layout.print("hop {d}", .{number}));
                declareCell(layout, layout.print("{d:.2} m long", .{hop.length}));
                declareCell(layout, layout.print("{d:.2} m high", .{hop.height}));
                declareCell(layout, layout.print("{d:.1} m/s", .{hop.speed}));
            });
        }
    });
}

fn declareCap(layout: *const Ui, demo: *const TechniqueDemo, cap: Cap) void {
    const theme = &layout.theme;
    var box: w.Box = .{ .width = .{ .fixed = cap.width }, .height = .{ .fixed = key_size }, .align_x = .center, .align_y = .center, .corner_radius = theme.control_radius };
    if (cap.key) |key| box.background = if (demo.isLit(key)) theme.accent else theme.control;
    w.box(box)({
        if (cap.key) |key| w.label(layout, key_names.get(key), .body);
    });
}

fn declareCell(layout: *const Ui, text: []const u8) void {
    w.box(.{ .width = .{ .fixed = column_width } })({
        w.label(layout, text, .dim);
    });
}
