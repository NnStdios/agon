//! Keys on the UI's panel for a player in a headset to point at, as a window
//! system gives real ones only to the window it has in front.

const std = @import("std");
const platform = @import("platform");
const ui = @import("ui");
const Key = platform.InputEvent.Key;
const w = ui.widgets;

/// Plain data.
pub const Keyboard = @This();

/// The rows of keys that type, with and without `shifted`; one more below them has the wide ones.
const rows = [_][2][]const u8{
    .{ "1234567890-=", "!@#$%^&*()_+" },
    .{ "qwertyuiop[]", "QWERTYUIOP{}" },
    .{ "asdfghjkl;'\\", "ASDFGHJKL:\"|" },
    .{ "zxcvbnm,./`", "ZXCVBNM<>?~" },
};
const columns = 12;
/// The keys of the last row, how many columns each takes, and what they say.
const wide = [_]struct { press: Press, columns: f32, name: []const u8 }{
    .{ .press = .shift, .columns = 2, .name = "Shift" },
    .{ .press = .{ .text = ' ' }, .columns = 5, .name = "Space" },
    .{ .press = .{ .key = .backspace }, .columns = 2.5, .name = "Back" },
    .{ .press = .{ .key = .enter }, .columns = 2.5, .name = "Enter" },
};
/// How much of the picture's width and height all of it takes at most, and how far from its edge it stays, pixels.
const share = [2]f32{ 0.62, 0.42 };
const margin = 12;
const gap = 3;
/// Over everything but the pointer.
const z_index = 200;

/// What a key does.
pub const Press = union(enum) {
    text: u8,
    key: Key,
    shift,
};

/// Whether the next character is a capital.
shifted: bool = false,
/// It lies at the top, clear of what is typed into below.
at_top: bool = false,

/// The picture's size, pixels, and how large a key is there.
pub const Size = struct {
    width: f32,
    height: f32,

    fn key(size: Size) f32 {
        return @floor(@min(size.width * share[0] / columns, size.height * share[1] / (rows.len + 1)));
    }
};

/// Places it for typing into what was pressed at the height `y`, pixels.
pub fn open(keyboard: *Keyboard, size: Size, y: f32) void {
    keyboard.* = .{ .at_top = y > size.height / 2 };
}

/// The first corner and the size of all of it, pixels.
fn area(keyboard: *const Keyboard, size: Size) [4]f32 {
    const key = size.key();
    const height = key * (rows.len + 1);
    return .{ @floor((size.width - key * columns) / 2), if (keyboard.at_top) margin else size.height - margin - height, key * columns, height };
}

/// Whether `at`, pixels, is on it, on a key or not.
pub fn covers(keyboard: *const Keyboard, size: Size, at: [2]f32) bool {
    const x, const y, const width, const height = keyboard.area(size);
    return at[0] >= x and at[1] >= y and at[0] < x + width and at[1] < y + height;
}

/// What the key at `at`, pixels, does; null beside all of them.
pub fn pressAt(keyboard: *const Keyboard, size: Size, at: [2]f32) ?Press {
    if (!keyboard.covers(size, at)) return null;
    const x, const y, _, _ = keyboard.area(size);
    const column = (at[0] - x) / size.key();
    const row: usize = @intFromFloat((at[1] - y) / size.key());
    if (row < rows.len) {
        const letters = rows[row][@intFromBool(keyboard.shifted)];
        const index: usize = @intFromFloat(column);
        return if (index < letters.len) .{ .text = letters[index] } else null;
    }
    var end: f32 = 0;
    for (wide) |one| {
        end += one.columns;
        if (column < end) return one.press;
    }
    return null;
}

/// Declares it, with the key at `pointer` lit. Call between `Ui.begin` and `Ui.end`.
pub fn declare(keyboard: *const Keyboard, layout: *ui.Ui, size: Size, pointer: ?[2]f32) void {
    const x, const y, const width, const height = keyboard.area(size);
    w.box(.{ .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = layout.theme.panel, .floating = .{ .anchor = .left_top, .offset = .{ x, y }, .z_index = z_index } })({});
    const key = size.key();
    for (rows, 0..) |row, i| {
        const letters = row[@intFromBool(keyboard.shifted)];
        for (0..letters.len) |column| {
            declareKey(layout, .{ x + key * @as(f32, @floatFromInt(column)), y + key * @as(f32, @floatFromInt(i)), key, key }, letters[column..][0..1], pointer, false);
        }
    }
    var at = x;
    for (wide) |one| {
        declareKey(layout, .{ at, y + key * rows.len, key * one.columns, key }, one.name, pointer, one.press == .shift and keyboard.shifted);
        at += key * one.columns;
    }
}

fn declareKey(layout: *ui.Ui, place: [4]f32, name: []const u8, pointer: ?[2]f32, held: bool) void {
    const x, const y, const width, const height = place;
    const theme = &layout.theme;
    const lit = if (pointer) |at| at[0] >= x and at[1] >= y and at[0] < x + width and at[1] < y + height else false;
    w.box(.{
        .width = .{ .fixed = width - 2 * gap },
        .height = .{ .fixed = height - 2 * gap },
        .background = if (held) theme.control_pressed else if (lit) theme.control_hovered else theme.control,
        .corner_radius = theme.control_radius,
        .align_x = .center,
        .align_y = .center,
        .floating = .{ .anchor = .left_top, .offset = .{ x + gap, y + gap }, .z_index = z_index + 1 },
    })({
        w.label(layout, name, .body);
    });
}

const testing = std.testing;

test "every key does what it says wherever it lies, and nothing beside them does anything" {
    const size: Size = .{ .width = 1600, .height = 900 };
    for ([_]f32{ 100, 800 }) |pressed_at| {
        var keyboard: Keyboard = .{};
        keyboard.open(size, pressed_at);
        try testing.expect(!keyboard.covers(size, .{ 800, pressed_at }));
        const x, const y, const width, const height = keyboard.area(size);
        const key = size.key();
        try testing.expectEqual(Press{ .text = 'q' }, keyboard.pressAt(size, .{ x + 1, y + key * 1.5 }).?);
        try testing.expectEqual(Press{ .text = '=' }, keyboard.pressAt(size, .{ x + width - 1, y + 1 }).?);
        try testing.expectEqual(Press.shift, keyboard.pressAt(size, .{ x + key, y + height - 1 }).?);
        try testing.expectEqual(Press{ .text = ' ' }, keyboard.pressAt(size, .{ x + key * 4, y + height - 1 }).?);
        try testing.expectEqual(Press{ .key = .enter }, keyboard.pressAt(size, .{ x + width - 1, y + height - 1 }).?);
        keyboard.shifted = true;
        try testing.expectEqual(Press{ .text = 'Q' }, keyboard.pressAt(size, .{ x + 1, y + key * 1.5 }).?);
        try testing.expectEqual(null, keyboard.pressAt(size, .{ x - 1, y + 1 }));
        try testing.expectEqual(null, keyboard.pressAt(size, .{ x + width - 1, y + key * 3.5 }));
    }
}
