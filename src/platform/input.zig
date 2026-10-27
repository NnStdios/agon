//! Translates SDL input events into `InputEvent`s; the only place that
//! knows SDL's scancodes and mouse button numbers.

const std = @import("std");
const sdl = @import("sdl.zig");
const InputEvent = @import("InputEvent.zig");

const Key = InputEvent.Key;

/// Fractional wheel travel not yet worth a whole notch, per axis.
pub const WheelRemainder = struct { x: f32 = 0, y: f32 = 0 };

/// Appends the input events `event` produces to `out`; non-input events
/// append nothing. Allocates through `gpa` only to grow `out`.
pub fn translate(
    event: *const sdl.Event,
    wheel: *WheelRemainder,
    out: *std.ArrayList(InputEvent),
    gpa: std.mem.Allocator,
) std.mem.Allocator.Error!void {
    switch (event.type) {
        .key_down, .key_up => {
            const key = keyFromScancode(event.key.scancode) orelse return;
            try out.append(gpa, .{ .time_ns = event.key.timestamp, .kind = .{ .key = .{
                .key = key,
                .down = event.key.down,
                .repeat = event.key.repeat,
            } } });
        },
        .mouse_button_down, .mouse_button_up => {
            const key = keyFromMouseButton(event.button.button) orelse return;
            try out.append(gpa, .{ .time_ns = event.button.timestamp, .kind = .{ .key = .{
                .key = key,
                .down = event.button.down,
            } } });
        },
        .mouse_motion => try out.append(gpa, .{ .time_ns = event.motion.timestamp, .kind = .{ .mouse_motion = .{
            .dx = event.motion.xrel,
            .dy = event.motion.yrel,
        } } }),
        .mouse_wheel => {
            const sign: f32 = if (event.wheel.direction == .flipped) -1 else 1;
            const x = takeNotches(&wheel.x, sign * event.wheel.x);
            const y = takeNotches(&wheel.y, sign * event.wheel.y);
            if (x == 0 and y == 0) return;
            try out.append(gpa, .{ .time_ns = event.wheel.timestamp, .kind = .{ .wheel = .{ .x = x, .y = y } } });
        },
        .text_input => {
            const text = event.text.text orelse return;
            try appendText(std.mem.span(text), event.text.timestamp, out, gpa);
        },
        else => {},
    }
}

/// Adds `delta` to `remainder` and removes the whole notches it now holds,
/// so smooth-scrolling devices still produce every notch exactly once.
fn takeNotches(remainder: *f32, delta: f32) i32 {
    remainder.* += delta;
    const notches = @trunc(remainder.*);
    remainder.* -= notches;
    return @intFromFloat(notches);
}

fn appendText(text: []const u8, time_ns: u64, out: *std.ArrayList(InputEvent), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    var rest = text;
    while (rest.len > 0) {
        const len = InputEvent.textChunkLen(rest, InputEvent.max_text_len);
        // Invalid UTF-8 longer than a chunk; dropping it beats looping forever.
        if (len == 0) return;
        var chunk: InputEvent.Text = .{ .len = @intCast(len), .bytes = undefined };
        @memcpy(chunk.bytes[0..len], rest[0..len]);
        try out.append(gpa, .{ .time_ns = time_ns, .kind = .{ .text = chunk } });
        rest = rest[len..];
    }
}

/// Source numbering: mouse2 is the right button, mouse3 the middle.
fn keyFromMouseButton(button: u8) ?Key {
    return switch (button) {
        sdl.button_left => .mouse1,
        sdl.button_right => .mouse2,
        sdl.button_middle => .mouse3,
        sdl.button_x1 => .mouse4,
        sdl.button_x2 => .mouse5,
        else => null,
    };
}

fn keyFromScancode(scancode: sdl.Scancode) ?Key {
    const index = @backingInt(scancode);
    return if (index < scancode_keys.len) scancode_keys[index] else null;
}

/// Scancode value to `Key`; covers every scancode a `Key` maps from.
const scancode_keys = blk: {
    var table: [512]?Key = @splat(null);
    // Keys whose name matches the scancode's name.
    for (std.meta.fieldNames(Key)) |name| {
        if (@hasField(sdl.Scancode, name)) table[@backingInt(@field(sdl.Scancode, name))] = @field(Key, name);
    }
    const renamed = [_]struct { sdl.Scancode, Key }{
        .{ .kp_divide, .kp_slash }, .{ .kp_period, .kp_del },
        .{ .@"return", .enter },    .{ .lshift, .shift },
        .{ .lctrl, .ctrl },         .{ .lalt, .alt },
        .{ .up, .uparrow },         .{ .down, .downarrow },
        .{ .left, .leftarrow },     .{ .right, .rightarrow },
        .{ .insert, .ins },         .{ .delete, .del },
        .{ .pageup, .pgup },        .{ .pagedown, .pgdn },
        .{ .apostrophe, .@"'" },    .{ .grave, .@"`" },
        .{ .comma, .@"," },         .{ .period, .@"." },
        .{ .slash, .@"/" },         .{ .backslash, .@"\\" },
        .{ .minus, .@"-" },         .{ .equals, .@"=" },
        .{ .leftbracket, .@"[" },   .{ .rightbracket, .@"]" },
    };
    for (renamed) |pair| table[@backingInt(pair[0])] = pair[1];
    break :blk table;
};

test "takeNotches carries fractions so smooth scrolling loses no notch" {
    var remainder: f32 = 0;
    try std.testing.expectEqual(@as(i32, 0), takeNotches(&remainder, 0.5));
    try std.testing.expectEqual(@as(i32, 1), takeNotches(&remainder, 0.75));
    try std.testing.expectEqual(@as(i32, 3), takeNotches(&remainder, 2.75));
    try std.testing.expectEqual(@as(i32, -1), takeNotches(&remainder, -1.5));
    try std.testing.expectEqual(@as(i32, 0), takeNotches(&remainder, 0));
}

test "translate queues every wheel event and splits long text" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(InputEvent) = .empty;
    defer out.deinit(gpa);
    var wheel: WheelRemainder = .{};

    var event: sdl.Event = undefined;
    event.wheel = std.mem.zeroes(@TypeOf(event.wheel));
    event.wheel.type = .mouse_wheel;
    event.wheel.y = 1;
    for (0..100) |_| try translate(&event, &wheel, &out, gpa);
    try std.testing.expectEqual(@as(usize, 100), out.items.len);

    out.clearRetainingCapacity();
    event.text = std.mem.zeroes(@TypeOf(event.text));
    event.text.type = .text_input;
    event.text.text = "0123456789abcdefghij";
    try translate(&event, &wheel, &out, gpa);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqualStrings("0123456789abcde", out.items[0].kind.text.slice());
    try std.testing.expectEqualStrings("fghij", out.items[1].kind.text.slice());
}

test "every key except the wheel has a scancode or mouse button" {
    var mapped: std.EnumSet(Key) = .empty;
    for (scancode_keys) |entry| if (entry) |key| mapped.insert(key);
    for (1..6) |button| mapped.insert(keyFromMouseButton(@intCast(button)).?);
    mapped.insert(.mwheelup);
    mapped.insert(.mwheeldown);
    try std.testing.expectEqual(std.enums.values(Key).len, mapped.count());
}
