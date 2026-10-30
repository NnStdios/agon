//! The player's saved settings: `config.cfg` in the user data folder,
//! holding the cvars changed from their defaults and every key binding as
//! console lines, run after `default.cfg` at startup. The first line is a
//! comment carrying the format version, so the file still runs with `exec`.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const Bindings = @import("Bindings.zig");

/// Where the client mounts the user data folder in the VFS.
pub const mount_point = "/user";

/// The saved settings, as `exec` names them (relative to the VFS root).
pub const exec_path = "user/config.cfg";

const vfs_path = "/" ++ exec_path;

/// Version of the `config.cfg` format; bump it when a saved line would be
/// read differently, and teach `read` to accept or convert the old one.
pub const version: u32 = 1;

const version_prefix = "# agon config version ";

const header = version_prefix ++ std.fmt.comptimePrint("{d}", .{version}) ++ "\n" ++
    \\# Agon settings: the cvars changed from their defaults, and every key binding.
    \\# Rewritten when the settings screen closes and on quit; put your own lines in autoexec.cfg.
    \\
;

/// What `save` writes; borrows both for one `Vfs.write`.
const Saved = struct {
    cvars: *const core.CvarRegistry,
    bindings: *const Bindings,

    fn write(ctx: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const saved: *const Saved = @ptrCast(@alignCast(ctx));
        try writeConfig(w, saved.cvars, saved.bindings);
    }
};

/// Writes the settings as console lines that restore them when run after
/// the defaults. Cvars at their default are left out, so a new default
/// still reaches players.
pub fn writeConfig(w: *std.Io.Writer, cvars: *const core.CvarRegistry, bindings: *const Bindings) std.Io.Writer.Error!void {
    try w.writeAll(header);
    try core.config_file.saveChanged(cvars, w);
    try bindings.save(w);
}

/// Replaces `config.cfg` in the user data folder; the old file stays when
/// this fails. Main thread only.
pub fn save(vfs: *core.Vfs, cvars: *const core.CvarRegistry, bindings: *const Bindings) core.Vfs.WriteError!void {
    const saved: Saved = .{ .cvars = cvars, .bindings = bindings };
    try vfs.write(vfs_path, .{ .ctx = &saved, .write = Saved.write });
}

/// The saved settings' text, or null when there are none yet or their
/// version is not `version` (logged; the next save replaces the file). The
/// caller frees it with `gpa`.
pub fn read(vfs: *core.Vfs, gpa: std.mem.Allocator) ?[]u8 {
    const text = vfs.read(vfs_path, gpa) orelse return null;
    const found = fileVersion(text) orelse {
        core.log.warn(.client, "{s} has no version line, ignoring it", .{exec_path});
        gpa.free(text);
        return null;
    };
    if (found != version) {
        core.log.warn(.client, "{s} is version {d}, this build reads {d}, ignoring it", .{ exec_path, found, version });
        gpa.free(text);
        return null;
    }
    return text;
}

/// The version on the first line of `text`, or null when that line is not a version line.
fn fileVersion(text: []const u8) ?u32 {
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    const line = std.mem.trimEnd(u8, text[0..end], "\r");
    if (!std.mem.startsWith(u8, line, version_prefix)) return null;
    return std.fmt.parseInt(u32, line[version_prefix.len..], 10) catch null;
}

/// Registers the test cvars: one of each type, with a range on the number.
fn registerTestCvars(cvars: *core.CvarRegistry) !void {
    _ = try cvars.register(.{ .name = "mouse_sensitivity", .default = .{ .floating = 2.5 }, .min = 0.01, .max = 20 });
    _ = try cvars.register(.{ .name = "window_mode", .default = .{ .integer = 0 }, .min = 0, .max = 2 });
    _ = try cvars.register(.{ .name = "render_vsync", .default = .{ .boolean = true } });
    _ = try cvars.register(.{ .name = "player_name", .default = .{ .string = "player" } });
}

const TestClient = struct {
    cvars: core.CvarRegistry,
    commands: core.CommandRegistry,
    bindings: Bindings,

    /// Registers everything and runs the default binds, as the client does at startup.
    fn init(client: *TestClient, gpa: std.mem.Allocator) !void {
        client.cvars = .init(gpa);
        client.commands = .init(gpa, &client.cvars);
        client.bindings = .init(gpa);
        try registerTestCvars(&client.cvars);
        try client.bindings.registerCommands(&client.commands);
        try client.bindings.set(.w, "+move_forward");
        try client.bindings.set(.space, "+jump");
    }

    fn deinit(client: *TestClient) void {
        client.bindings.deinit();
        client.commands.deinit();
        client.cvars.deinit();
    }
};

test "saved settings restore every changed cvar and bind, and leave defaults out" {
    const gpa = std.testing.allocator;
    var before: TestClient = undefined;
    try before.init(gpa);
    defer before.deinit();
    try before.cvars.set("mouse_sensitivity", .{ .floating = 1.37 });
    try before.cvars.set("render_vsync", .{ .boolean = false });
    try before.cvars.set("player_name", .{ .string = "a \"quoted\" # name" });
    before.bindings.clear(.space);
    try before.bindings.set(.mouse1, "+attack");

    var text = std.Io.Writer.Allocating.init(gpa);
    defer text.deinit();
    try writeConfig(&text.writer, &before.cvars, &before.bindings);
    try std.testing.expect(std.mem.indexOf(u8, text.written(), "window_mode") == null);

    var after: TestClient = undefined;
    try after.init(gpa);
    defer after.deinit();
    var output = std.Io.Writer.Allocating.init(gpa);
    defer output.deinit();
    var lines = std.mem.splitScalar(u8, text.written(), '\n');
    while (lines.next()) |line| after.commands.execute(line, &output.writer);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "error") == null);

    for (before.cvars.list(), after.cvars.list()) |want, got| {
        try std.testing.expect(core.Cvar.valuesEqual(want.value, got.value));
    }
    for (std.enums.values(platform.InputEvent.Key)) |key| {
        const want = before.bindings.get(key) orelse {
            try std.testing.expectEqual(@as(?[]const u8, null), after.bindings.get(key));
            continue;
        };
        try std.testing.expectEqualStrings(want, after.bindings.get(key).?);
    }
}

test "saving through the VFS writes config.cfg into the user mount" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var user_dir = core.Vfs.DirSource{ .io = io, .dir = tmp.dir, .writable = true };
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    try vfs.mount(mount_point, user_dir.source());
    try std.testing.expectEqual(@as(?[]u8, null), read(&vfs, gpa));

    var client: TestClient = undefined;
    try client.init(gpa);
    defer client.deinit();
    try client.cvars.set("window_mode", .{ .integer = 1 });
    try save(&vfs, &client.cvars, &client.bindings);

    const text = read(&vfs, gpa) orelse return error.TestUnexpectedResult;
    defer gpa.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, header));
    try std.testing.expect(std.mem.indexOf(u8, text, "\nwindow_mode 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\nbind w \"+move_forward\"\n") != null);
}

test "the version line is read back, and anything else on the first line is no version" {
    try std.testing.expectEqual(@as(?u32, version), fileVersion(header));
    try std.testing.expectEqual(@as(?u32, 7), fileVersion("# agon config version 7\r\nbind w x\n"));
    try std.testing.expectEqual(@as(?u32, null), fileVersion("bind w x\n# agon config version 1\n"));
    try std.testing.expectEqual(@as(?u32, null), fileVersion("# agon config version x1\n"));
    try std.testing.expectEqual(@as(?u32, null), fileVersion(""));
}

test "settings with another version or none are not loaded" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var user_dir = core.Vfs.DirSource{ .io = io, .dir = tmp.dir, .writable = true };
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    try vfs.mount(mount_point, user_dir.source());

    try tmp.dir.writeFile(io, .{ .sub_path = "config.cfg", .data = "# agon config version 2\nwindow_mode 1\n" });
    try std.testing.expectEqual(@as(?[]u8, null), read(&vfs, gpa));
    try tmp.dir.writeFile(io, .{ .sub_path = "config.cfg", .data = "window_mode 1\n" });
    try std.testing.expectEqual(@as(?[]u8, null), read(&vfs, gpa));
}
