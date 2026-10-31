//! The packed material both `model_format` and `map_format` store: what a
//! glTF metallic-roughness material says, with its images as KTX2 paths
//! relative to the packed file's folder.

const std = @import("std");
const packed_sections = @import("packed_sections.zig");

pub const Str = packed_sections.Str;

pub const AlphaMode = enum(u32) { @"opaque", mask, blend };

pub const Material = extern struct {
    name: Str = .empty,
    /// Linear RGBA multiplier.
    base_color: [4]f32 = @splat(1),
    /// Empty when untextured.
    base_color_texture: Str = .empty,
    /// Tangent-space normals, +Y up the image; empty when flat.
    normal_texture: Str = .empty,
    /// Scales the normal map's X and Y.
    normal_scale: f32 = 1,
    /// Roughness in green, metalness in blue; empty when none.
    metallic_roughness_texture: Str = .empty,
    metallic: f32 = 1,
    roughness: f32 = 1,
    /// Linear RGB light given off, which may go over 1.
    emissive: [3]f32 = @splat(0),
    /// Multiplies `emissive`; empty when none.
    emissive_texture: Str = .empty,
    alpha_mode: AlphaMode = .@"opaque",
    /// With `AlphaMode.mask`, alpha below this is not drawn.
    alpha_cutoff: f32 = 0.5,
    /// 1 draws back faces too.
    double_sided: u32 = 0,
};

/// The material's image paths, in a fixed order.
pub fn textures(material: Material) [4]Str {
    return .{ material.base_color_texture, material.normal_texture, material.metallic_roughness_texture, material.emissive_texture };
}

/// Whether `material`'s enum and strings are sound, for a file whose strings are `strings_len` bytes.
pub fn valid(material: Material, strings_len: usize) bool {
    if (!packed_sections.inRange(material.name.offset, material.name.len, strings_len)) return false;
    for (textures(material)) |path| {
        if (!packed_sections.inRange(path.offset, path.len, strings_len)) return false;
    }
    return std.enums.tagName(AlphaMode, material.alpha_mode) != null;
}
