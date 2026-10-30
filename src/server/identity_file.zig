//! The server's identity key pair, kept in a file so it stays the same
//! across restarts and clients that joined before keep trusting it. The
//! file is a header line with its format version, then the secret key as
//! hex; only the server's user may read it.

const std = @import("std");
const core = @import("core");
const net = @import("net");
const log = core.log;
const KeyPair = net.key_exchange.KeyPair;
const X25519 = std.crypto.dh.X25519;

/// Where the key lives in the VFS, under the server's writable data folder.
pub const path = "/server/server_identity.key";

/// The file's first line; the number is the format version.
const header = "agon server identity 1\n";

const secret_hex_len = 2 * X25519.secret_length;

pub const Error = error{
    /// The file exists but is not a key this version reads; it is left alone.
    InvalidKeyFile,
} || core.Vfs.WriteError;

/// The key pair saved at `path`, or a new one saved there when there is
/// none. A new key is generated from `io`'s randomness.
pub fn loadOrCreate(vfs: *core.Vfs, io: std.Io, gpa: std.mem.Allocator) Error!KeyPair {
    if (vfs.read(path, gpa)) |text| {
        defer {
            std.crypto.secureZero(u8, text);
            gpa.free(text);
        }
        return parse(text) orelse {
            log.err(.server, "{s} is not a key file this version reads; move it away to make a new key", .{path});
            return error.InvalidKeyFile;
        };
    }
    const key_pair: KeyPair = .generate(io);
    var file: KeyFile = .{ .secret_key = key_pair.secret_key };
    defer std.crypto.secureZero(u8, &file.secret_key);
    try vfs.write(path, .{ .ctx = &file, .write = KeyFile.write, .owner_only = true });
    log.info(.server, "made a new identity key, saved to {s}", .{path});
    return key_pair;
}

fn parse(text: []const u8) ?KeyPair {
    if (!std.mem.startsWith(u8, text, header)) return null;
    const hex = std.mem.trimEnd(u8, text[header.len..], "\r\n");
    if (hex.len != secret_hex_len) return null;
    var secret_key: [X25519.secret_length]u8 = undefined;
    _ = std.fmt.hexToBytes(&secret_key, hex) catch return null;
    return .{ .secret_key = secret_key, .public_key = X25519.recoverPublicKey(secret_key) };
}

const KeyFile = struct {
    secret_key: [X25519.secret_length]u8,

    fn write(ctx: *const anyopaque, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const file: *const KeyFile = @ptrCast(@alignCast(ctx));
        var hex = std.fmt.bytesToHex(file.secret_key, .lower);
        defer std.crypto.secureZero(u8, &hex);
        try writer.writeAll(header);
        try writer.writeAll(&hex);
        try writer.writeByte('\n');
    }
};

const testing = std.testing;

test "a new key is saved once and loaded unchanged after, and a broken file is refused" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var source: core.Vfs.DirSource = .{ .io = testing.io, .dir = tmp.dir, .writable = true };
    var vfs: core.Vfs = .init(testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/server", source.source());

    const made = try loadOrCreate(&vfs, testing.io, testing.allocator);
    const loaded = try loadOrCreate(&vfs, testing.io, testing.allocator);
    try testing.expectEqual(made.secret_key, loaded.secret_key);
    try testing.expectEqual(made.public_key, loaded.public_key);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "server_identity.key", .data = header ++ "zz\n" });
    try testing.expectError(error.InvalidKeyFile, loadOrCreate(&vfs, testing.io, testing.allocator));
}
