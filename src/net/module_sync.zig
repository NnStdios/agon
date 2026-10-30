//! Making sure a client runs the server's modules: the server's
//! `handshake.Welcome` names each one by id and content hash, and the client
//! leaves, naming the module, when it cannot load one of them as the server
//! has it. Downloading a missing module is not done yet.

const std = @import("std");
const handshake = @import("handshake.zig");

/// A module the client cannot load as the server has it.
pub const Problem = struct {
    /// Borrowed from the welcome.
    id: []const u8,
    kind: Kind,

    pub const Kind = enum {
        /// No module with this id is installed.
        missing,
        /// The installed module's files hash to something else.
        different,
        /// The installed module cannot be read or is broken; the log says why.
        unusable,
    };

    /// One sentence for the player naming the module and what is wrong.
    pub fn write(problem: Problem, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (problem.kind) {
            .missing => try writer.print("The server needs the module '{s}', which is not installed.", .{problem.id}),
            .different => try writer.print("The installed module '{s}' differs from the server's; install the server's version.", .{problem.id}),
            .unusable => try writer.print("The installed module '{s}' cannot be loaded; see the log.", .{problem.id}),
        }
    }
};

/// The client's part: checks that it has the modules a server requires, and
/// loads them when it does.
pub const Check = struct {
    ctx: *anyopaque,
    /// Called once, with the welcome's modules in load order, before any
    /// snapshot is taken in. Returns the first module the client cannot
    /// load, or null once it loaded them all.
    check: *const fn (ctx: *anyopaque, required: []const handshake.Welcome.Module) error{OutOfMemory}!?Problem,
};
