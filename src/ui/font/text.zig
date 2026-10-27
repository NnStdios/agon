//! Lays a UTF-8 string out with a face's advances and adds one quad per
//! glyph to a draw list. Each glyph is its own quad with its own rectangle
//! and colour, so per-character effects can move or tint them later.
//! Shaping (kerning, ligatures) and missing-glyph fallback come with the shaper.

const std = @import("std");
const renderer = @import("renderer");
const GlyphAtlas = @import("GlyphAtlas.zig");

const DrawList = renderer.DrawList;
const Renderer = renderer.Renderer;

/// Font sizes text accepts, in pixels; larger glyphs would not fit a page.
pub const max_size = 256;

/// How to draw a run of text.
pub const Style = struct {
    face: GlyphAtlas.FaceId,
    /// Pixel size, 1..`max_size`.
    size: u16,
    color: DrawList.Color,
};

/// Adds `utf8` to `list` with its first line's top-left at `origin`
/// (content pixels). `\n` starts a new line; invalid UTF-8 draws U+FFFD.
/// Glyphs the atlas cannot fit this frame are skipped (see `GlyphAtlas`).
pub fn draw(list: *DrawList, gfx: *Renderer, atlas: *GlyphAtlas, style: Style, utf8: []const u8, origin: [2]f32) GlyphAtlas.Error!void {
    std.debug.assert(style.size > 0 and style.size <= max_size);
    const face = atlas.faceOf(style.face);
    const metrics = face.metrics(style.size) catch return;
    var pen_x = origin[0];
    var baseline = @round(origin[1] + metrics.ascent);
    var codepoints: Codepoints = .{ .bytes = utf8 };
    while (codepoints.next()) |codepoint| {
        if (codepoint == '\n') {
            pen_x = origin[0];
            baseline += @round(metrics.line_height);
            continue;
        }
        const glyph = try atlas.glyph(gfx, style.face, style.size, face.glyphIndex(codepoint)) orelse continue;
        if (glyph.texture) |texture| {
            const rect: DrawList.Rect = .{
                .x = @round(pen_x) + @as(f32, @floatFromInt(glyph.left)),
                .y = baseline - @as(f32, @floatFromInt(glyph.top)),
                .width = @floatFromInt(glyph.width),
                .height = @floatFromInt(glyph.height),
            };
            try list.texturedQuad(rect, texture, glyph.uv, style.color);
        }
        pen_x += glyph.advance;
    }
}

/// Decodes UTF-8 one codepoint at a time, turning each invalid byte into U+FFFD.
const Codepoints = struct {
    bytes: []const u8,
    index: usize = 0,

    fn next(it: *Codepoints) ?u21 {
        if (it.index >= it.bytes.len) return null;
        const rest = it.bytes[it.index..];
        const len = std.unicode.utf8ByteSequenceLength(rest[0]) catch return it.invalid();
        if (len > rest.len) return it.invalid();
        const codepoint = std.unicode.utf8Decode(rest[0..len]) catch return it.invalid();
        it.index += len;
        return codepoint;
    }

    fn invalid(it: *Codepoints) u21 {
        it.index += 1;
        return std.unicode.replacement_character;
    }
};

const testing = std.testing;

fn expectCodepoints(utf8: []const u8, expected: []const u21) !void {
    var it: Codepoints = .{ .bytes = utf8 };
    for (expected) |codepoint| try testing.expectEqual(@as(?u21, codepoint), it.next());
    try testing.expectEqual(@as(?u21, null), it.next());
}

test "codepoints decode UTF-8 and replace each invalid byte" {
    try expectCodepoints("a\u{e9}\u{1f600}", &.{ 'a', 0xe9, 0x1f600 });
    try expectCodepoints("", &.{});
    try expectCodepoints("\xffa", &.{ 0xfffd, 'a' });
    try expectCodepoints("a\xe2\x82", &.{ 'a', 0xfffd, 0xfffd });
    try expectCodepoints("\xc0\x80", &.{ 0xfffd, 0xfffd });
}
