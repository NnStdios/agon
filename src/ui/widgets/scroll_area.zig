const std = @import("std");
const zclay = @import("zclay");
const Ui = @import("../Ui.zig");
const SmoothScroll = @import("../SmoothScroll.zig");
const layout = @import("layout.zig");

/// Opens a box that scrolls its children vertically, eased by `scroll`,
/// which the caller keeps across frames; the wheel scrolls it while the
/// pointer is over it. Close it as `layout.box`:
/// `scrollArea(ui, id, &scroll, .{ .height = .grow })({ ... })`. Scroll
/// areas inside scroll areas are not supported: the outer one takes the wheel.
pub inline fn scrollArea(ui: *Ui, id: Ui.Id, scroll: *SmoothScroll, options: layout.Box) fn (void) void {
    const element = id.element();
    advance(ui, element, scroll);
    var declaration = layout.declaration(options);
    declaration.id = element;
    declaration.clip = .{ .vertical = true, .child_offset = .{ .x = 0, .y = -scroll.position } };
    return zclay.UI()(declaration);
}

/// Applies the wheel and eases `scroll` for this frame, against the
/// previous frame's content and view heights. Scrolling closes an open
/// drop-down, whose list would otherwise stay put while its box moves.
fn advance(ui: *Ui, element: zclay.ElementId, scroll: *SmoothScroll) void {
    const data = zclay.getScrollContainerData(element);
    const limit = if (data.found) data.content_dimensions.h - data.scroll_container_dimensions.h else 0;
    if (ui.pointerOver(element)) {
        const notches = ui.takeWheel();
        if (notches != 0) {
            scroll.scrollBy(-notches * ui.theme.scroll_step, limit);
            ui.popup = null;
        }
    }
    scroll.clamp(limit);
    scroll.update(ui.input.dt);
}

const testing = std.testing;
const TestUi = @import("TestUi.zig");

const ScrollScene = struct {
    scroll: SmoothScroll = .{},

    fn declare(scene: *ScrollScene, ui: *Ui) void {
        scrollArea(ui, .{ .name = "list" }, &scene.scroll, .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } })({
            for (0..20) |_| layout.box(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 30 } })({});
        });
    }
};

test "the wheel scrolls an area towards its end, stopping there, and not while the pointer is outside" {
    var fixture: TestUi = undefined;
    try fixture.init();
    defer fixture.deinit();
    var scene: ScrollScene = .{};
    fixture.frame(.{}, &scene, ScrollScene.declare);
    const inside = TestUi.centerOf(Ui.Id.element(.{ .name = "list" }));

    fixture.frame(.{ .pointer = inside, .wheel = .{ 0, -1 } }, &scene, ScrollScene.declare);
    try testing.expectEqual(fixture.ui.theme.scroll_step, scene.scroll.target);
    try testing.expect(scene.scroll.position > 0 and scene.scroll.position < scene.scroll.target);

    fixture.frame(.{ .pointer = inside, .wheel = .{ 0, -100 } }, &scene, ScrollScene.declare);
    try testing.expectEqual(20 * 30 - 100, scene.scroll.target);

    fixture.frame(.{ .pointer = .{ 1200, 700 }, .wheel = .{ 0, 100 } }, &scene, ScrollScene.declare);
    try testing.expectEqual(20 * 30 - 100, scene.scroll.target);
}

test "scrolling an area closes an open drop-down" {
    var fixture: TestUi = undefined;
    try fixture.init();
    defer fixture.deinit();
    var scene: ScrollScene = .{};
    fixture.frame(.{}, &scene, ScrollScene.declare);
    const inside = TestUi.centerOf(Ui.Id.element(.{ .name = "list" }));
    fixture.ui.popup = 1;
    fixture.frame(.{ .pointer = inside }, &scene, ScrollScene.declare);
    try testing.expectEqual(1, fixture.ui.popup);
    fixture.frame(.{ .pointer = inside, .wheel = .{ 0, -1 } }, &scene, ScrollScene.declare);
    try testing.expectEqual(null, fixture.ui.popup);
}
