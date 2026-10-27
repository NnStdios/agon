//! UI layer: Clay layout, fonts and text, the console, and HUD hosting.
//! Clay and FreeType types never leave this layer.

const std = @import("std");
const zclay = @import("zclay");

/// One font file: glyph lookup, rasterising, and line metrics.
pub const FontFace = @import("font/FontFace.zig");
/// Rasterised glyphs cached in GPU textures.
pub const GlyphAtlas = @import("font/GlyphAtlas.zig");
/// Draws strings into a draw list, one quad per glyph.
pub const text = @import("font/text.zig");
/// The font built into the engine (Maple Mono, SIL Open Font License 1.1),
/// used whenever no other font is loaded.
pub const bundled_font: []const u8 = @import("bundled_font").data;

test {
    _ = &FontFace;
    _ = &GlyphAtlas;
    _ = &text;
    _ = @import("font/ShelfPacker.zig");
}

test "zclay compiles on this Zig version" {
    @setEvalBranchQuota(100_000);
    std.testing.refAllDecls(zclay);
}

test "the bundled font loads and has the glyphs the engine relies on" {
    var face: FontFace = try .init(bundled_font, "bundled");
    defer face.deinit();
    for ("Aa0?") |char| try std.testing.expect(face.glyphIndex(char) != 0);
    const metrics = try face.metrics(16);
    try std.testing.expect(metrics.ascent > 0 and metrics.descent > 0);
    try std.testing.expect(metrics.line_height > 0);
    const glyph = try face.render(face.glyphIndex('A'), 16);
    try std.testing.expect(glyph.width > 0 and glyph.height > 0 and glyph.advance > 0);
}
