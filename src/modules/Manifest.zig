//! A module's `module.zon`: who it is, which engine API and other modules it
//! needs, and where its scripts start. Parsed and validated in one step, so a
//! `Manifest` value is always well-formed.

const std = @import("std");
const core = @import("core");
const log = core.log;
const vfs_path = core.vfs_path;

const Manifest = @This();

/// The manifest format this engine reads, from the file's `manifest_version`.
pub const format_version: u32 = 1;

/// Longest module id, bytes; the connect handshake carries ids up to this.
pub const id_size_max = 64;

/// A module's content hash (SHA-256), written in the file as 64 hex digits.
pub const Hash = [32]u8;

/// Another module this one needs loaded before it.
pub const Dependency = struct {
    id: []const u8,
    /// Oldest compatible version: a later one with the same major version
    /// satisfies it too.
    version: std.SemanticVersion,

    /// Whether a module at `version` can stand in for this dependency.
    pub fn satisfiedBy(dependency: Dependency, version: std.SemanticVersion) bool {
        return version.major == dependency.version.major and version.order(dependency.version) != .lt;
    }
};

/// Every parse problem is logged with the manifest's origin and reported as
/// `InvalidManifest`.
pub const ParseError = error{ OutOfMemory, InvalidManifest };

arena: std.heap.ArenaAllocator,
id: []const u8,
version: std.SemanticVersion,
/// The host API version the module was written against; see
/// `ModuleManager.engine_api_version`.
engine_api_version: u32,
dependencies: []const Dependency,
/// The script the server's runtime starts, relative to the module root; null
/// for a module with nothing to run on the server.
entry: ?[]const u8,
/// The script each client's runtime starts, likewise; null for a module with
/// nothing to run on clients.
client_entry: ?[]const u8,
content_hash: ?Hash,

/// The file as written; converted and validated into a `Manifest`.
const File = struct {
    manifest_version: u32,
    id: []const u8,
    version: []const u8,
    engine_api_version: u32,
    dependencies: []const FileDependency = &.{},
    entry: ?[]const u8 = null,
    client_entry: ?[]const u8 = null,
    content_hash: ?[]const u8 = null,
};

const FileDependency = struct {
    id: []const u8,
    version: []const u8,
};

/// Read before the whole file, so a newer format is refused by its version
/// instead of by its unknown fields.
const Header = struct {
    manifest_version: u32,
};

/// Parses `text`, the contents of a `module.zon`. `origin` names the file in
/// log messages. The result owns all its memory; free it with `deinit`.
pub fn parse(allocator: std.mem.Allocator, text: []const u8, origin: []const u8) ParseError!Manifest {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const source = try a.dupeSentinel(u8, text, 0);

    const header = try parseZon(Header, allocator, a, source, origin, true);
    if (header.manifest_version != format_version) {
        log.warn(.modules, "{s}: manifest_version {d} is not supported, this engine reads {d}", .{ origin, header.manifest_version, format_version });
        return error.InvalidManifest;
    }
    const file = try parseZon(File, allocator, a, source, origin, false);

    try checkId(file.id, origin);
    const dependencies = try a.alloc(Dependency, file.dependencies.len);
    for (file.dependencies, dependencies, 0..) |written, *dependency, i| {
        try checkId(written.id, origin);
        for (file.dependencies[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.id, written.id)) {
                log.warn(.modules, "{s}: dependency '{s}' is listed twice", .{ origin, written.id });
                return error.InvalidManifest;
            }
        }
        dependency.* = .{ .id = written.id, .version = try parseVersion(written.version, origin) };
    }
    for ([_]?[]const u8{ file.entry, file.client_entry }) |written| {
        const entry = written orelse continue;
        if (!vfs_path.isSafeRelative(entry)) {
            log.warn(.modules, "{s}: entry '{s}' is not a path inside the module", .{ origin, entry });
            return error.InvalidManifest;
        }
    }

    return .{
        .arena = arena,
        .id = file.id,
        .version = try parseVersion(file.version, origin),
        .engine_api_version = file.engine_api_version,
        .dependencies = dependencies,
        .entry = file.entry,
        .client_entry = file.client_entry,
        .content_hash = if (file.content_hash) |hex| try parseHash(hex, origin) else null,
    };
}

/// Frees everything `parse` allocated, including every slice in the manifest.
pub fn deinit(manifest: *Manifest) void {
    manifest.arena.deinit();
}

fn parseZon(
    T: type,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    source: [:0]const u8,
    origin: []const u8,
    ignore_unknown_fields: bool,
) ParseError!T {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = ignore_unknown_fields,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            log.warn(.modules, "invalid manifest:\n{f}", .{diagnostics.fmt(origin)});
            return error.InvalidManifest;
        },
    };
}

/// Ids name a VFS folder and go over the wire, so they are kept to one plain
/// path component: lowercase letters, digits, `_` and `-`.
fn checkId(id: []const u8, origin: []const u8) ParseError!void {
    if (id.len == 0 or id.len > id_size_max) {
        log.warn(.modules, "{s}: module id '{s}' must be 1 to {d} bytes", .{ origin, id, id_size_max });
        return error.InvalidManifest;
    }
    for (id) |c| {
        const allowed = std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '_' or c == '-';
        if (!allowed) {
            log.warn(.modules, "{s}: module id '{s}' may only use a-z, 0-9, '_' and '-'", .{ origin, id });
            return error.InvalidManifest;
        }
    }
}

fn parseVersion(text: []const u8, origin: []const u8) ParseError!std.SemanticVersion {
    return std.SemanticVersion.parse(text) catch {
        log.warn(.modules, "{s}: version '{s}' is not a semantic version like 1.2.0", .{ origin, text });
        return error.InvalidManifest;
    };
}

fn parseHash(hex: []const u8, origin: []const u8) ParseError!Hash {
    var hash: Hash = undefined;
    if (hex.len != 2 * hash.len) {
        log.warn(.modules, "{s}: content_hash must be {d} hex digits", .{ origin, 2 * hash.len });
        return error.InvalidManifest;
    }
    _ = std.fmt.hexToBytes(&hash, hex) catch {
        log.warn(.modules, "{s}: content_hash '{s}' is not hex", .{ origin, hex });
        return error.InvalidManifest;
    };
    return hash;
}

test "a full manifest parses" {
    const text =
        \\.{
        \\    .manifest_version = 1,
        \\    .id = "zombie",
        \\    .version = "1.4.2",
        \\    .engine_api_version = 1,
        \\    .dependencies = .{
        \\        .{ .id = "weapons", .version = "2.1.0" },
        \\        .{ .id = "hud", .version = "0.3.0" },
        \\    },
        \\    .entry = "scripts/main.lua",
        \\    .client_entry = "scripts/client.lua",
        \\    .content_hash = "00112233445566778899aabbccddeeff00112233445566778899AABBCCDDEEFF",
        \\}
    ;
    var manifest = try parse(std.testing.allocator, text, "test");
    defer manifest.deinit();

    try std.testing.expectEqualStrings("zombie", manifest.id);
    try std.testing.expectEqual(std.SemanticVersion{ .major = 1, .minor = 4, .patch = 2 }, manifest.version);
    try std.testing.expectEqual(1, manifest.engine_api_version);
    try std.testing.expectEqual(2, manifest.dependencies.len);
    try std.testing.expectEqualStrings("hud", manifest.dependencies[1].id);
    try std.testing.expectEqual(3, manifest.dependencies[1].version.minor);
    try std.testing.expectEqualStrings("scripts/main.lua", manifest.entry.?);
    try std.testing.expectEqualStrings("scripts/client.lua", manifest.client_entry.?);
    try std.testing.expectEqual(0x11, manifest.content_hash.?[1]);
    try std.testing.expectEqual(0xff, manifest.content_hash.?[31]);
}

test "optional manifest fields default to none" {
    const text =
        \\.{ .manifest_version = 1, .id = "maps", .version = "1.0.0", .engine_api_version = 1 }
    ;
    var manifest = try parse(std.testing.allocator, text, "test");
    defer manifest.deinit();

    try std.testing.expectEqual(0, manifest.dependencies.len);
    try std.testing.expectEqual(null, manifest.entry);
    try std.testing.expectEqual(null, manifest.client_entry);
    try std.testing.expectEqual(null, manifest.content_hash);
}

test "a manifest of another format version is refused, even with fields this one lacks" {
    const text =
        \\.{ .manifest_version = 2, .id = "maps", .version = "1.0.0", .engine_api_version = 1, .icon = "a.png" }
    ;
    try std.testing.expectError(error.InvalidManifest, parse(std.testing.allocator, text, "test"));
}

test "malformed manifests are refused" {
    const cases = [_][]const u8{
        "",
        ".{ .manifest_version = 1, .id = \"maps\"",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .unknown = 3 }",
        ".{ .manifest_version = 1, .id = \"\", .version = \"1.0.0\", .engine_api_version = 1 }",
        ".{ .manifest_version = 1, .id = \"Maps\", .version = \"1.0.0\", .engine_api_version = 1 }",
        ".{ .manifest_version = 1, .id = \"a/b\", .version = \"1.0.0\", .engine_api_version = 1 }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0\", .engine_api_version = 1 }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = -1 }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .entry = \"../x.lua\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .entry = \"/x.lua\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .client_entry = \"../x.lua\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .content_hash = \"abcd\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .content_hash = \"zz112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\" }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .dependencies = .{ .{ .id = \"a\", .version = \"x\" } } }",
        ".{ .manifest_version = 1, .id = \"maps\", .version = \"1.0.0\", .engine_api_version = 1, .dependencies = .{ .{ .id = \"a\", .version = \"1.0.0\" }, .{ .id = \"a\", .version = \"1.1.0\" } } }",
    };
    for (cases) |text| {
        try std.testing.expectError(error.InvalidManifest, parse(std.testing.allocator, text, "test"));
    }
}

test "an id of the longest allowed length parses and one byte more is refused" {
    const longest: [id_size_max]u8 = @splat('a');
    const too_long: [id_size_max + 1]u8 = @splat('a');
    var buf: [256]u8 = undefined;
    const format = ".{{ .manifest_version = 1, .id = \"{s}\", .version = \"1.0.0\", .engine_api_version = 1 }}";

    var manifest = try parse(std.testing.allocator, try std.fmt.bufPrint(&buf, format, .{&longest}), "test");
    manifest.deinit();
    try std.testing.expectError(error.InvalidManifest, parse(std.testing.allocator, try std.fmt.bufPrint(&buf, format, .{&too_long}), "test"));
}

test "a dependency is satisfied by its version or a later one of the same major" {
    const dependency: Dependency = .{ .id = "weapons", .version = .{ .major = 2, .minor = 1, .patch = 0 } };
    try std.testing.expect(dependency.satisfiedBy(.{ .major = 2, .minor = 1, .patch = 0 }));
    try std.testing.expect(dependency.satisfiedBy(.{ .major = 2, .minor = 5, .patch = 3 }));
    try std.testing.expect(!dependency.satisfiedBy(.{ .major = 2, .minor = 0, .patch = 9 }));
    try std.testing.expect(!dependency.satisfiedBy(.{ .major = 3, .minor = 0, .patch = 0 }));
    try std.testing.expect(!dependency.satisfiedBy(.{ .major = 2, .minor = 1, .patch = 0, .pre = "beta" }));
}
