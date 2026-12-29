//! The in-game HUD: crosshair, health, and ammo. Draws replicated state only.

const sim = @import("sim");
const ui = @import("ui");
const Ui = ui.Ui;
const w = ui.widgets;

const z_index = 10;
const margin = 24;

/// What to leave out.
pub const Options = struct {
    /// Off where the middle of the picture is not where shots go, as in a headset.
    crosshair: bool = true,
    /// Off where health and rounds are shown elsewhere, by `declareStatus`.
    status: bool = true,
};

/// Declares the HUD for `player`. Call between `Ui.begin` and `Ui.end`.
pub fn declare(layout: *Ui, player: sim.PlayerState, weapons: *const sim.WeaponSet, options: Options) void {
    w.box(.{ .floating = .{ .anchor = .center_center, .z_index = z_index } })({
        w.label(layout, if (player.dead) "you died" else if (options.crosshair) "+" else "", .body);
    });
    if (!options.status) return;
    var status = backed(layout);
    status.floating = .{ .anchor = .left_bottom, .offset = .{ margin, -margin }, .z_index = z_index };
    w.box(status)({
        declareStatus(layout, player, weapons);
    });
}

/// The lines that say how `player` is and what is left in the weapon in hand.
pub fn declareStatus(layout: *Ui, player: sim.PlayerState, weapons: *const sim.WeaponSet) void {
    var state = player;
    w.label(layout, layout.print("Health {d}", .{player.health}), .body);
    const held = state.weapon.inHand();
    const definition = weapons.get(held.weapon -% 1) orelse return;
    const name = sim.WeaponDefinition.text(&definition.name);
    if (definition.stats.magazine == 0) {
        w.label(layout, name, .body);
    } else if (state.weapon.reloading) {
        w.label(layout, layout.print("{s} reloading", .{name}), .body);
    } else {
        w.label(layout, layout.print("{s} {d} / {d}", .{ name, held.magazine, held.reserve }), .body);
    }
}

/// A box for text over the scene, dark behind it so that it can be read over anything.
pub fn backed(layout: *const Ui) w.Box {
    return .{ .background = layout.theme.panel, .corner_radius = layout.theme.control_radius, .padding = layout.theme.control_padding };
}
