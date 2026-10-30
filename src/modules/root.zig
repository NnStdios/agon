//! Modules: game content loaded at runtime, their manifests, the loader,
//! and the script runtimes. Shared by the client and the dedicated server.

/// A module's parsed and validated `module.zon`.
pub const Manifest = @import("Manifest.zig");

/// Finds installed modules, orders them by dependency, and mounts them into the VFS.
pub const ModuleManager = @import("ModuleManager.zig");

test {
    _ = &Manifest;
    _ = &ModuleManager;
}
