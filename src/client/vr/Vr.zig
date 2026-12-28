//! The game in a headset, in a build with `-Dvr`. The head looks, a stick
//! moves and the other turns, and the weapon is where the hand holding it is
//! and shoots where that points.
//!
//! Servers know nothing of it: a player there has one eye and one way they
//! look, from which shots go. So the look sent while the weapon is used is the
//! one from that eye to what it points at, with moving turned to match, and
//! otherwise it is the head's, as jumps are strafed and ladders climbed by it.
//! The view leans and crouches with the real head around that eye (`Body.zig`).

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const physics = @import("physics");
const platform = @import("platform");
const sim = @import("sim");
const netcode = @import("netcode");
const ui = @import("ui");
const vr = @import("vr");
const App = @import("app").App;
const AppVr = @import("app_vr").AppVr;
const Belt = @import("Belt.zig");
const Body = @import("Body.zig");
const Buttons = @import("Buttons.zig");
const Camera = @import("../Camera.zig");
const Sight = @import("Sight.zig");
const Swing = @import("Swing.zig");
const Throwing = @import("Throwing.zig");
const debug_light = @import("../debug_light.zig");

const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;
const Hand = vr.Controllers.Hand;
const InputCommand = sim.InputCommand;
const angles = core.math.angles;

/// Must not move after `connect`. Main thread only.
pub const Vr = @This();

/// Farthest the weapon's aim is met with the eye's, m.
const aim_distance_max = 200;
/// Nearer than this the eye's look and the hand's differ too much to match, m.
const aim_distance_min = 1;
/// How large the mark of what would be hit looks, m for each metre away.
const mark_size = 0.006;
/// And how far before it the mark floats, so as not to sink into it.
const mark_ahead_share = 0.02;
const mark_color: renderer.DrawList.Color = .{ 1, 0.1, 0.05, 0.8 };
/// The least room kept between the head and a wall, m.
const head_radius = 0.12;
const near_plane = 0.03;
/// How far a stick is pushed before it does anything.
const stick_dead_zone = 0.15;
/// How far the turning stick is pushed for a step, and let go for the next.
const turn_at = 0.7;
const turn_again_at = 0.35;
/// Lines the menu scrolls in a second with the stick pushed all the way.
const scroll_lines_per_second = 12;
const pointer_size = 14;
const shot_vibration_seconds = 0.04;
const grab_vibration_seconds = 0.03;
const pin_vibration_seconds = 0.08;
/// How near the free hand has to be to the other to pull the pin of what that holds, m.
const pin_reach = 0.25;
/// How fast a hand moves, m/s, for a weapon it lets go of to fly off instead of going back to the body.
const swing_speed_min = 1.5;
/// How long the server is told that the fist closes round something.
const grab_ticks = 16;
const burst_vibration_seconds = 0.3;
const near_vibration_seconds = 0.02;
/// Moving this fast, m/s, or turning at all darkens the edges as far as `vr_narrow_sight` goes.
const narrow_speed = 3;
/// How long the edges take to darken or clear all the way.
const narrow_seconds = 0.25;
const players_max = 64;
/// As a short press of a key would last, so that no lost packet loses it.
const weapon_change_ticks = 16;
/// How long the look stays the weapon's once its trigger is let go, for what is thrown then.
const aim_kept_ticks = 32;
/// As a press of a key for a jump lasts, long enough for no lost packet to lose it.
const jump_ticks = 8;
/// More between two frames, s, is a pause.
const frame_seconds_max = 0.1;

headset: ?vr.Headset = null,
/// Shows the game while there is a headset to show it in.
shown: ?AppVr = null,
/// What the headset wants drawn now; null while it shows nothing.
frame: ?vr.Session.Frame = null,
buttons: Buttons = .{},
body: Body = .{ .yaw = 0 },
belt: Belt = .{},
/// Which slots have a weapon, as of the last `sight`.
carries: [Belt.slots]bool = @splat(false),
/// Which of those are thrown.
thrown_kinds: [Belt.slots]bool = @splat(false),
/// The pin of what is in the closed fist is pulled.
primed: bool = false,
/// The free hand pulled it, and has not opened since.
pin_in_hand: bool = false,
swing: Swing = .{},
/// Where the hand with the weapon was seen last, in play space.
grip_seen: Vec3 = .zero,
/// What a fist opened round in this frame, for `aim` to place in the world.
let_go: ?struct { primed: bool, velocity: Vec3 } = null,
throwing: ?Throwing = null,
/// The hand with the weapon from the simulated player's eye, turned as in the world, as of the last `aim`.
hand: Pose = .{},
/// The weapon lying about that this hand reaches, as of the last `aim`.
near: ?struct { is_thrown: bool } = null,
/// For this many more ticks the server is told that the fist closed.
grab_ticks_left: u8 = 0,
/// How many things the player had taken up as of the last `command`; null before the first.
taken_seen: ?u8 = null,
/// How many shots had been fired when the pin was pulled; null until the next `command`.
shots_held: ?u8 = null,
/// The hand whose trigger switched the torch, until it is let go.
torch_hand: ?Hand = null,
/// The real jump under way was passed on, and its key is held for this many more ticks.
jumped: bool = false,
jump_ticks_left: u8 = 0,
/// Where the player looked by the last `aim`; null before the first.
aim_yaw: ?f32 = null,
turned: bool = false,
menu_was_open: bool = false,
/// The weapon to change to, one after or before the one in hand.
weapon_step: ?enum { next, previous } = null,
/// The slot being changed to, whose key is held for this many more ticks.
weapon_slot: u8 = 0,
weapon_ticks_left: u8 = 0,
/// For this many more ticks the look sent is the weapon's.
aim_ticks_left: u8 = 0,
shots_seen: ?u8 = null,
/// Where the simulated player's eye was drawn last; null before the first.
eye_seen: ?Vec3 = null,
/// When the frame before is seen, on the headset's clock, ns.
time_before: ?i64 = null,
/// How dark the edges are, as a share of `vr_narrow_sight`.
narrowed: f32 = 0,

/// Finds a headset, unless the game was started with `--flat`, and returns
/// `config` as it takes to show the app there. Without one, which is logged,
/// it is unchanged, and the game is played in its window.
pub fn connect(game: *Vr, gpa: std.mem.Allocator, args: std.process.Args, config: App.Config) App.Config {
    var it = args.iterate();
    while (it.next()) |arg| if (std.mem.eql(u8, arg, "--flat")) return config;
    game.headset = vr.Headset.init(gpa, "Agon") catch return config;
    var hosted = config;
    hosted.vulkan_host = AppVr.host(&game.headset.?);
    return hosted;
}

/// Lets the headset go. Call after `App.deinit`.
pub fn disconnect(game: *Vr) void {
    if (game.headset) |*headset| headset.deinit();
    game.headset = null;
}

/// Registers the headset's cvars.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try AppVr.registerCvars(cvars);
    _ = try cvars.register(.{
        .name = "vr_left_handed",
        .description = "Hold the weapon in the left hand; every button and stick changes sides with it",
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "vr_turn_degrees",
        .description = "How far a push of the stick turns",
        .default = .{ .floating = 30 },
        .min = 5,
        .max = 180,
        .step = 5,
    });
    _ = try cvars.register(.{
        .name = "vr_belt",
        .description = "Take weapons from your body by closing a fist there, and hold them for as long as it stays closed; off, one is always in hand",
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "vr_turn_speed",
        .description = "Degrees a second the stick turns smoothly; 0 turns in steps of vr_turn_degrees, which makes fewer people sick",
        .default = .{ .floating = 180 },
        .min = 0,
        .max = 720,
        .step = 10,
    });
    _ = try cvars.register(.{
        .name = "vr_move_with_hand",
        .description = "Move where the free hand points, not where the head looks",
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "vr_lean_distance_max",
        .description = "How far the head can lean away from the player's middle before the player comes along, m",
        .default = .{ .floating = 0.5 },
        .min = 0,
        .max = 2,
        .step = 0.05,
    });
    _ = try cvars.register(.{
        .name = "vr_jump_speed_min",
        .description = "How fast your head has to rise for a real jump to be one in the game, m/s; less takes smaller hops, and in the end standing up fast",
        .default = .{ .floating = 0.8 },
        .min = 0.3,
        .max = 3,
        .step = 0.05,
    });
    _ = try cvars.register(.{
        .name = "vr_throw_speed_multiplier",
        .description = "How much faster what you throw flies than your hand moved; things here fall twice as fast as real ones, and nothing leaves a controller as it would a hand",
        .default = .{ .floating = 4 },
        .min = 0.5,
        .max = 10,
        .step = 0.1,
    });
    _ = try cvars.register(.{
        .name = "vr_narrow_sight",
        .description = "How much the edges darken while you move or turn smoothly, which makes fewer people sick; 0 never darkens them",
        .default = .{ .floating = 0 },
        .min = 0,
        .max = 1,
        .step = 0.05,
    });
    _ = try cvars.register(.{
        .name = "vr_aim_mark",
        .description = "Mark what the weapon points at",
        .default = .{ .boolean = true },
    });
}

/// Starts showing the game and registers the headset's commands. Call before
/// `App.start`, with the cvars registered. A headset that fails is logged,
/// and the game is played in its window.
pub fn start(game: *Vr, app: *App) core.CommandRegistry.Error!void {
    try game.buttons.registerCommands(&app.commands);
    try app.commands.register(.{ .name = "vr_recenter", .description = "stand upright: takes where you are and how high your head is as standing in the middle", .handler = cmdRecenter, .ctx = game });
    try app.commands.register(.{ .name = "vr_menu", .description = "open the menu, or go back in it", .handler = cmdMenu, .ctx = app });
    try app.commands.register(.{ .name = "vr_next_weapon", .description = "draw the next weapon you carry", .handler = cmdNextWeapon, .ctx = game });
    try app.commands.register(.{ .name = "vr_previous_weapon", .description = "draw the weapon before it", .handler = cmdPreviousWeapon, .ctx = game });
    if (game.headset) |*headset| {
        game.shown = @as(AppVr, undefined);
        game.shown.?.init(app, headset) catch |err| {
            core.log.warn(.client, "the headset cannot show the game: {t}", .{err});
            game.shown = null;
        };
    }
}

/// Stops showing it. Call before `App.deinit`. With the GPU lost this ends the program.
pub fn stop(game: *Vr) void {
    if (game.shown) |*shown| {
        shown.deinit();
        // The headset's software would never return from being let go, and the window stay.
        if (shown.gpu_lost) std.c._exit(1);
    }
    game.shown = null;
}

/// Waits for the headset, starts `app`'s frame, and does what the
/// controllers' sticks and buttons ask, which use the menu while it is open.
/// Null when the game should end.
pub fn beginFrame(game: *Vr, app: *App, menu_open: bool) (std.mem.Allocator.Error || renderer.Renderer.DrawError)!?App.Frame {
    game.frame = if (game.shown) |*shown| try shown.beginFrame() else null;
    // A headset nobody looks into says nothing of the player, who may play on in the window.
    if (game.frame) |frame| if (!frame.visible) {
        game.frame = null;
        // It is put on anew, maybe by who stands elsewhere.
        game.body.standing_height = null;
        game.belt.recenter();
    };
    const started = try app.beginFrame() orelse return null;
    const frame = game.frame orelse {
        app.ui_input.pointer = null;
        // Without focus or a headset nothing is held any more.
        if (game.buttons.down.contains(.weapon_trigger)) try click(app, false);
        game.buttons.update(.empty, false, &app.commands, app.console.writer());
        return started;
    };
    const shown = &game.shown.?;
    const weapon = shown.controllers.get(game.weaponHand());
    const free = shown.controllers.get(game.freeHand());
    const taken = menu_open or app.console.is_open;
    if (frame.recentered) {
        game.body.recenter(frame.head);
        game.belt.recenter();
        game.aim_yaw = null;
    }
    // Some frames are not shown, and then more than a period went by.
    const passed = if (game.time_before) |before| @as(f32, @floatFromInt(frame.time - before)) / std.time.ns_per_s else 0;
    game.time_before = frame.time;
    const seconds = std.math.clamp(passed, 0, frame_seconds_max);
    game.body.follow(frame.head, .{ .lean_distance_max = number(&app.cvars, "vr_lean_distance_max"), .jump_speed_min = number(&app.cvars, "vr_jump_speed_min") }, seconds);
    game.belt.follow(frame.head, seconds);
    if (!taken) game.turn(frame, weapon.stick[0], &app.cvars);

    if (menu_open and !game.menu_was_open) shown.recenterUi();
    game.menu_was_open = menu_open;
    app.ui_input.pointer = if (taken and weapon.aim != null) shown.uiPointer(weapon.aim.?) else null;
    const trigger_was = game.buttons.down.contains(.weapon_trigger);
    if (weapon.buttons.trigger != trigger_was and (taken or trigger_was)) try click(app, weapon.buttons.trigger and taken);
    if (taken) app.ui_input.wheel[1] += pastDeadZone(weapon.stick)[1] * scroll_lines_per_second * frame.period_seconds;

    var down = Buttons.read(weapon, free, game.buttons.down);
    if (weapon.grip) |grip| {
        game.grip_seen = grip.position;
        game.swing.add(weapon.velocity, seconds);
    }
    game.pullPin(taken, &down);
    try game.useBelt(frame.head, taken, &down, &app.cvars);
    game.buttons.update(down, taken, &app.commands, app.console.writer());
    return started;
}

/// Takes and lets go of what the player wears, and switches their torch,
/// whose trigger is left out of `down`.
fn useBelt(game: *Vr, head: Pose, taken: bool, down: *Buttons.Set, cvars: *core.CvarRegistry) std.mem.Allocator.Error!void {
    const controllers = &game.shown.?.controllers;
    const mirrored = game.weaponHand() == .left;
    const weapon = controllers.get(game.weaponHand());
    // A controller out of touch says nothing of the fist round it.
    if (weapon.connected and !isClosed(weapon, game.holdsThrown())) game.openFist(head, mirrored);
    if (!weapon.connected) game.swing = .{};
    if (!taken and game.belt.holding == null and cvars.boolean("vr_belt")) game.closeFist(head, weapon, mirrored);

    for ([_]Hand{ game.weaponHand(), game.freeHand() }, [_]Buttons.Button{ .weapon_trigger, .free_trigger }) |hand, trigger| {
        const state = controllers.get(hand);
        if (!state.buttons.trigger and game.torch_hand == hand) game.torch_hand = null;
        const armed = hand == game.weaponHand() and !game.emptyHanded();
        const pulls_pin = hand == game.freeHand() and (game.pin_in_hand or game.holdsThrown());
        if (!taken and !armed and !pulls_pin and state.pressed.trigger) if (state.grip) |grip| {
            if (game.belt.reachesTorch(head, grip.position, mirrored)) {
                game.torch_hand = hand;
                controllers.vibrate(hand, 0.5, grab_vibration_seconds);
                debug_light.switchTorch(cvars) catch |err| switch (err) {
                    error.OutOfMemory => |other| return other,
                    else => unreachable, // the light's cvars are registered, and these values in their ranges
                };
            }
        };
        if (game.torch_hand == hand) down.remove(trigger);
    }
}

/// Lets go of what the fist holds, which goes back to its place on the body, or flies as the hand
/// moved: what is thrown does so but for one whose pin is in at its place, and all else in a swing.
fn openFist(game: *Vr, head: Pose, mirrored: bool) void {
    const slot = game.belt.holding orelse return;
    game.belt.holding = null;
    defer game.primed = false;
    const velocity = game.swing.thrown();
    const is_shot = game.thrown_kinds[slot];
    if (!game.primed and game.belt.reachesPlace(head, game.grip_seen, slot, mirrored)) return;
    if (!is_shot and velocity.length() < swing_speed_min) return;
    game.let_go = .{ .primed = game.primed, .velocity = velocity };
    game.throwing = .{ .slot = slot, .is_shot = is_shot };
}

/// Closes the fist round what it finds: a weapon that lies about, which the server is asked for, or
/// else one on the body. What is thrown takes the whole hand, grip and trigger.
fn closeFist(game: *Vr, head: Pose, weapon: *const vr.Controllers.State, mirrored: bool) void {
    const grip = weapon.grip orelse return;
    if (game.near) |near| {
        if (closes(weapon, near.is_thrown)) game.grab_ticks_left = grab_ticks;
        return;
    }
    const slot = game.belt.reached(head, grip.position, mirrored, game.carries) orelse return;
    if (!closes(weapon, game.thrown_kinds[slot])) return;
    game.belt.holding = slot;
    game.draws(slot);
    game.primed = false;
    game.shown.?.controllers.vibrate(game.weaponHand(), 0.5, grab_vibration_seconds);
}

/// Whether `hand` is closed as far as holding a thing takes, one `is_thrown` or another.
fn isClosed(hand: *const vr.Controllers.State, is_thrown: bool) bool {
    return hand.buttons.squeeze and (!is_thrown or hand.buttons.trigger);
}

/// Whether it became so in this frame.
fn closes(hand: *const vr.Controllers.State, is_thrown: bool) bool {
    return isClosed(hand, is_thrown) and (hand.pressed.squeeze or (is_thrown and hand.pressed.trigger));
}

/// Has the free hand pull the pin of what the other holds by closing on it. For as long as the
/// other holds such a thing, and until this one opens again, its buttons do nothing else.
fn pullPin(game: *Vr, taken: bool, down: *Buttons.Set) void {
    const controllers = &game.shown.?.controllers;
    const free = controllers.get(game.freeHand());
    if (!free.buttons.squeeze and !free.buttons.trigger) game.pin_in_hand = false;
    const holds = game.holdsThrown();
    if (!taken and !game.primed and holds and (free.pressed.squeeze or free.pressed.trigger)) if (free.grip) |grip| {
        if (grip.position.sub(game.grip_seen).length() < pin_reach) {
            game.primed = true;
            game.pin_in_hand = true;
            game.shots_held = null;
            game.vibrateBoth(pin_vibration_seconds);
        }
    };
    if (!game.pin_in_hand and !holds) return;
    down.remove(.free_squeeze);
    down.remove(.free_trigger);
}

fn vibrateBoth(game: *Vr, seconds: f32) void {
    for ([_]Hand{ .left, .right }) |hand| game.shown.?.controllers.vibrate(hand, 1, seconds);
}

/// Whether the closed fist holds something that is thrown by opening it.
fn holdsThrown(game: *const Vr) bool {
    return if (game.belt.holding) |slot| game.thrown_kinds[slot] else false;
}

/// Whether the player would have to take a weapon from their belt first.
fn emptyHanded(game: *const Vr) bool {
    const shown = &game.shown.?;
    return game.belt.holding == null and shown.app.cvars.boolean("vr_belt") and shown.controllers.get(game.weaponHand()).grip != null;
}

/// Presses the key of `slot` for the next ticks.
fn draws(game: *Vr, slot: u8) void {
    game.weapon_slot = slot;
    game.weapon_ticks_left = weapon_change_ticks;
}

/// Whether the frame is shown in the headset.
pub fn isShowing(game: *const Vr) bool {
    return game.frame != null;
}

/// Turns `camera`, the look the server is told, from the simulated player's
/// eye at `eye` to what the weapon points at, or where the head looks while
/// no controller is seen.
pub fn aim(game: *Vr, camera: *Camera, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession, eye: Vec3) void {
    const frame = game.frame orelse return;
    if (game.aim_yaw) |before| {
        // The mouse, or a new map, turned the player since.
        const turned = angles.deltaRadians(before, camera.yaw);
        if (turned != 0) game.body.turn(frame.head, turned);
    } else game.body.face(frame.head, camera.yaw);
    const origin = game.placeRoom(collision, session, eye, 1);
    game.hand.position = origin.apply(game.grip_seen).sub(eye);
    if (game.weaponAim()) |hand| game.hand.rotation = within(origin, hand).rotation;
    game.feelNear(collision, session, eye);
    if (game.let_go) |let_go| {
        game.let_go = null;
        const velocity = origin.rotation.rotate(let_go.velocity).scale(number(&game.shown.?.app.cvars, "vr_throw_speed_multiplier"));
        if (game.throwing) |*throwing| throwing.hand = .init(if (let_go.primed) .lets_go_primed else .lets_go, game.hand, velocity);
    }
    const pointer: Pose = if (game.weaponAim()) |hand| within(origin, hand) else .{ .position = eye, .rotation = within(origin, frame.head).rotation };
    const target = pointedAt(pointer.position, forwardOf(pointer), collision, session) orelse pointer.position.add(forwardOf(pointer).scale(aim_distance_max));
    const reach = @max(aim_distance_min, target.sub(pointer.position).length());
    const look = pointer.position.add(forwardOf(pointer).scale(reach)).sub(eye);
    const limit = angles.toRadians(session.movement.look_pitch_degrees_max);
    camera.yaw = std.math.atan2(look.x, look.z);
    camera.pitch = std.math.clamp(std.math.atan2(look.y, @sqrt(look.x * look.x + look.z * look.z)), -limit, limit);
    game.aim_yaw = camera.yaw;
}

/// Finds the weapon lying about that an empty hand reaches, and has the hand feel it.
fn feelNear(game: *Vr, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession, eye: Vec3) void {
    const was_near = game.near != null;
    game.near = null;
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    if (!game.emptyHanded()) return;
    const hand = sim.World.handPosition(collision, eye, game.hand.position);
    var nearest: f32 = sim.World.hand_reach;
    for (interpolation.entities()) |entry| {
        if (entry.components.body == null) continue;
        const body = (interpolation.sample(entry.entity) orelse continue).body orelse continue;
        const kind = session.body_kinds.get(body.kind) orelse continue;
        const index = session.weapons.find(sim.BodyDefinition.text(&kind.name)) orelse continue;
        const distance = kind.stats.nearestPoint(.{ .position = body.position, .rotation = body.rotation.normalized() }, hand).sub(hand).length();
        if (distance >= nearest) continue;
        nearest = distance;
        game.near = .{ .is_thrown = session.weapons.get(index).?.stats.fired_by == .throw };
    }
    if (game.near != null and !was_near) game.shown.?.controllers.vibrate(game.weaponHand(), 0.3, near_vibration_seconds);
}

/// Adds to `from_keys`, which looks toward `aim_yaw`, what the sticks and
/// the real body do: moving, crouching, and changing weapons. It looks where
/// moving goes instead while the weapon is not used.
pub fn command(game: *Vr, from_keys: InputCommand, aim_yaw: f32, player: sim.PlayerState) InputCommand {
    const frame = game.frame orelse return from_keys;
    const shown = &game.shown.?;
    var result = from_keys;
    const free = shown.controllers.get(game.freeHand());
    const stick = pastDeadZone(free.stick);
    const by_hand = shown.app.cvars.boolean("vr_move_with_hand");
    const toward = if (by_hand and free.aim != null) Body.yawOf(free.aim.?.rotation) + game.body.yaw else game.body.lookYaw(frame.head);
    const keys: [2]f32 = .{ InputCommand.axisToFloat(from_keys.side), InputCommand.axisToFloat(from_keys.forward) };
    const buttons = from_keys.buttons;
    game.aim_ticks_left -|= 1;
    var other = buttons;
    other.jump = false;
    other.crouch = false;
    other.walk = false;
    if (other != InputCommand.Buttons{}) game.aim_ticks_left = aim_kept_ticks;
    var yaw = aim_yaw;
    if (game.aim_ticks_left == 0) {
        yaw = toward;
        result.yaw = InputCommand.yawFromRadians(toward);
        result.pitch = InputCommand.pitchFromRadians(std.math.asin(std.math.clamp(forwardOf(frame.head).y, -1, 1)));
    }
    const moved = turnedMove(.{ keys[0] + stick[0], keys[1] + stick[1] }, toward - yaw);
    result.side = InputCommand.axisFromFloat(moved[0]);
    result.forward = InputCommand.axisFromFloat(moved[1]);
    if (game.body.crouches) result.buttons.crouch = true;
    if (game.body.jumps and !game.jumped) {
        game.jump_ticks_left = jump_ticks;
        result.presses.jump +|= 1;
    }
    game.jumped = game.body.jumps;
    if (game.jump_ticks_left > 0) {
        game.jump_ticks_left -= 1;
        result.buttons.jump = true;
    }
    if (game.holdsThrown()) result.buttons.attack = false;
    if (game.emptyHanded()) {
        result.buttons.attack = false;
        result.buttons.attack2 = false;
        result.buttons.reload = false;
    }
    if (game.weapon_step) |step| {
        game.weapon_step = null;
        game.draws(nextSlot(player.weapon, if (step == .next) 1 else slots - 1));
        if (game.belt.holding != null) game.belt.holding = game.weapon_slot;
    }
    game.takeUp(player.weapon);
    // The server may have changed it, as by giving the player another.
    if (game.belt.holding) |slot| if (game.weapon_ticks_left == 0 and player.weapon.held != slot) game.draws(slot);
    if (game.weapon_ticks_left > 0) {
        game.weapon_ticks_left -= 1;
        switch (game.weapon_slot) {
            0 => result.buttons.weapon_1 = true,
            1 => result.buttons.weapon_2 = true,
            2 => result.buttons.weapon_3 = true,
            3 => result.buttons.weapon_4 = true,
            else => result.buttons.weapon_5 = true,
        }
    }
    if (game.throwing) |*throwing| {
        const drawn = game.weapon_ticks_left > 0 and game.weapon_slot != throwing.slot;
        if (drawn and throwing.flies or !throwing.step(player.weapon, &result)) game.throwing = null;
    } else if (game.grab_ticks_left > 0) {
        game.grab_ticks_left -= 1;
        result.hand = .init(.grabs, game.hand, .zero);
    } else if (game.primed) {
        const shots_before = game.shots_held orelse player.weapon.shots_fired;
        game.shots_held = shots_before;
        if (player.weapon.shots_fired == shots_before) {
            result.hand = .init(.holds_primed, game.hand, .zero);
        } else {
            // It went off in the hand.
            game.belt.holding = null;
            game.primed = false;
            game.vibrateBoth(burst_vibration_seconds);
        }
    }
    return result;
}

/// Has the fist hold what the server says it took up. If it opened since, `useBelt` lets go of it in the next frame.
fn takeUp(game: *Vr, weapon: sim.WeaponState) void {
    const seen = game.taken_seen orelse weapon.taken;
    game.taken_seen = weapon.taken;
    if (weapon.taken == seen) return;
    game.grab_ticks_left = 0;
    game.belt.holding = weapon.held;
    game.primed = weapon.tookPrimed();
    game.shots_held = null;
    game.shown.?.controllers.vibrate(game.weaponHand(), 0.5, grab_vibration_seconds);
}

/// Where everything of the player is for this frame, `alpha` of the way from
/// the tick before to the latest, with the simulated player's eye at `eye`
/// looking as `camera`, and as `kicked` with the recoil of their weapon.
pub fn sight(game: *Vr, camera: Camera, kicked: Camera, eye: Vec3, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession, alpha: f32) Sight {
    const frame = game.frame orelse return .{ .camera = kicked.view(eye), .head = eye, .head_forward = camera.forward(), .hand = eye, .hand_forward = kicked.forward(), .light = eye, .light_forward = kicked.forward() };
    const shown = &game.shown.?;
    const origin = game.placeRoom(collision, session, eye, alpha);
    const head = within(origin, frame.head);
    var seen: Sight = .{
        .camera = shown.headCamera(frame, .{ .origin = origin, .near = near_plane }),
        .head = head.position,
        .head_forward = forwardOf(head),
        .hand = head.position,
        .hand_forward = kicked.forward(),
        .empty_handed = game.emptyHanded(),
        // The torch is worn, and turned to where the player looks.
        .light = origin.apply(game.belt.torch(frame.head, game.weaponHand() == .left)),
        .light_forward = forwardOf(head),
    };
    if (game.weaponAim()) |hand| {
        const pointer = within(origin, hand);
        const grip = shown.controllers.get(game.weaponHand()).grip orelse hand;
        seen.hand = pointer.position;
        seen.hand_forward = forwardOf(pointer);
        seen.weapon = .{ .position = origin.apply(grip.position), .rotation = pointer.rotation };
    }
    if (session.prediction) |*prediction| {
        var weapon = prediction.current.weapon;
        const weapons = &session.weapons;
        for (&game.carries, &game.thrown_kinds, 0..) |*carries, *is_thrown, slot| {
            const carried = weapon.carried(@intCast(slot));
            const definition = weapons.get(carried.weapon -% 1);
            is_thrown.* = if (definition) |one| one.stats.fired_by == .throw else false;
            carries.* = definition != null and (!is_thrown.* or carried.magazine + carried.reserve > 0 or weapons.infinite_ammo != .off);
        }
    }
    if (shown.app.cvars.boolean("vr_belt")) for (&seen.worn, game.carries, 0..) |*place, carried, slot| {
        const worn = game.belt.worn(frame.head, @intCast(slot), game.weaponHand() == .left) orelse continue;
        if (carried) place.* = within(origin, worn);
    };
    if (shown.app.cvars.boolean("vr_aim_mark") and !seen.empty_handed and !game.holdsThrown()) seen.aimed_at = pointedAt(eye, kicked.forward(), collision, session);
    game.narrow(frame, eye);
    if (session.prediction) |*prediction| game.feelShot(prediction.current.weapon.shots_fired);
    return seen;
}

/// Darkens the edges of sight while the player moves and their body does not.
fn narrow(game: *Vr, frame: vr.Session.Frame, eye: Vec3) void {
    const shown = &game.shown.?;
    const moved = if (game.eye_seen) |before| eye.sub(before).length() else 0;
    game.eye_seen = eye;
    if (frame.period_seconds <= 0) return;
    const turns = number(&shown.app.cvars, "vr_turn_speed") > 0 and pastDeadZone(shown.controllers.get(game.weaponHand()).stick)[0] != 0;
    const wanted: f32 = if (turns) 1 else @min(moved / frame.period_seconds / narrow_speed, 1);
    const step = frame.period_seconds / narrow_seconds;
    game.narrowed += std.math.clamp(wanted - game.narrowed, -step, step);
    shown.narrowed = game.narrowed * number(&shown.app.cvars, "vr_narrow_sight");
}

/// Draws the frame for the headset; false when it shows none and the caller
/// is to draw its own. Call last between `App.beginUi` and `App.endFrame`.
pub fn draw(game: *Vr, app: *App, seen: Sight) AppVr.DrawError!bool {
    const frame = game.frame orelse return false;
    const shown = &game.shown.?;
    if (seen.aimed_at) |point| {
        const from_head = point.sub(seen.head);
        const size = from_head.length() * mark_size;
        try app.draw_list.drawSprite(.{ .position = seen.head.add(from_head.scale(1 - mark_ahead_share)), .size = .{ size, size }, .color = mark_color });
    }
    const origin = game.body.origin(frame.head, seen.head);
    if (app.ui_input.pointer) |at| {
        const theme = &app.layout.theme;
        const half: f32 = pointer_size / 2.0;
        ui.widgets.box(.{
            .width = .{ .fixed = pointer_size },
            .height = .{ .fixed = pointer_size },
            .background = theme.accent,
            .corner_radius = half,
            .floating = .{ .anchor = .left_top, .offset = .{ at[0] - half, at[1] - half }, .z_index = std.math.maxInt(i16) },
        })({});
    }
    try shown.draw(frame, .{ .origin = origin, .near = near_plane });
    return true;
}

/// Shows what was drawn. Call after `App.endFrame`.
pub fn endFrame(game: *Vr) void {
    if (game.shown) |*shown| shown.endFrame();
}

fn turn(game: *Vr, frame: vr.Session.Frame, stick: f32, cvars: *const core.CvarRegistry) void {
    const speed = number(cvars, "vr_turn_speed");
    if (speed > 0) {
        const pushed = pastDeadZone(.{ stick, 0 })[0];
        if (pushed != 0) game.body.turn(frame.head, angles.toRadians(pushed * speed * frame.period_seconds));
        return;
    }
    if (@abs(stick) < turn_again_at) game.turned = false;
    if (game.turned or @abs(stick) < turn_at) return;
    game.turned = true;
    game.body.turn(frame.head, angles.toRadians(std.math.copysign(number(cvars, "vr_turn_degrees"), stick)));
}

/// The room's place in the world, with the head kept out of walls.
fn placeRoom(game: *Vr, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession, eye: Vec3, alpha: f32) Pose {
    const head = game.frame.?.head;
    const wanted = game.body.headPosition(head, .{ .position = eye, .drop = eyeDrop(session, alpha) });
    const move = wanted.sub(eye);
    const box: physics.CollisionWorld.Box = .{ .half_extents = .{ .x = head_radius, .y = head_radius, .z = head_radius } };
    const free = if (collision.castBox(box, eye, move)) |hit| hit.fraction else 1;
    return game.body.origin(head, eye.add(move.scale(free)));
}

/// How much lower than standing the simulated player's eye is, as `Prediction.eye` has it.
fn eyeDrop(session: *const netcode.ServerSession, alpha: f32) f32 {
    const prediction = if (session.prediction) |*prediction| prediction else return 0;
    const amount = std.math.lerp(prediction.previous.crouch_amount, prediction.current.crouch_amount, alpha);
    return session.movement.eye_height_standing - sim.crouch.eyeHeight(&session.movement, amount);
}

fn feelShot(game: *Vr, shots_fired: u8) void {
    if (game.shots_seen) |seen| if (shots_fired != seen) {
        game.shown.?.controllers.vibrate(game.weaponHand(), 0.8, shot_vibration_seconds);
    };
    game.shots_seen = shots_fired;
}

fn weaponHand(game: *const Vr) Hand {
    return if (game.shown.?.app.cvars.boolean("vr_left_handed")) .left else .right;
}

fn freeHand(game: *const Vr) Hand {
    return if (game.weaponHand() == .left) .right else .left;
}

fn weaponAim(game: *const Vr) ?Pose {
    return game.shown.?.controllers.get(game.weaponHand()).aim;
}

/// What is hit first from `from` along `forward`: the map, or another player where they are shown.
fn pointedAt(from: Vec3, forward: Vec3, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession) ?Vec3 {
    var hitboxes: [players_max]?sim.HitboxHistory.Hitbox = @splat(null);
    if (session.interpolation) |*interpolation| for (interpolation.entities()) |entry| {
        const id = entry.components.player orelse continue;
        if (id >= players_max or id == session.playerId()) continue;
        const state = (interpolation.sample(entry.entity) orelse continue).player_state orelse continue;
        if (state.dead) continue;
        const box = sim.crouch.box(&session.movement, state.crouch_amount);
        const center = state.position.add(box.center);
        hitboxes[id] = .{ .entity = entry.entity, .min = center.sub(box.half_extents), .max = center.add(box.half_extents) };
    };
    const ray: sim.Hitscan = .{ .origin = from, .translation = forward.scale(aim_distance_max) };
    return if (ray.cast(collision, &hitboxes)) |hit| hit.point else null;
}

const slots = Belt.slots;

/// The slot `step` places on from the one in hand that has a weapon, going round.
fn nextSlot(weapon: sim.WeaponState, step: u8) u8 {
    var state = weapon;
    var slot = state.held;
    for (0..slots) |_| {
        slot = (slot + step) % slots;
        if (state.carried(slot).weapon != 0) return slot;
    }
    return state.held;
}

/// `move`, right and ahead of who looks a turn of `radians` right of the
/// aim, as right and ahead of the aim; no faster than one way alone.
fn turnedMove(move: [2]f32, radians: f32) [2]f32 {
    const length = @sqrt(move[0] * move[0] + move[1] * move[1]);
    const scale = if (length > 1) 1 / length else 1;
    const side = move[0] * scale;
    const forward = move[1] * scale;
    return .{ side * @cos(radians) + forward * @sin(radians), forward * @cos(radians) - side * @sin(radians) };
}

/// `stick` without the small pushes of a thumb at rest, growing from 0 past them.
fn pastDeadZone(stick: [2]f32) [2]f32 {
    const pushed = @sqrt(stick[0] * stick[0] + stick[1] * stick[1]);
    if (pushed <= stick_dead_zone) return .{ 0, 0 };
    const scale = @min(1, (pushed - stick_dead_zone) / (1 - stick_dead_zone)) / pushed;
    return .{ stick[0] * scale, stick[1] * scale };
}

/// Tells `app` that the mouse's button went down or up, for the UI under the pointer.
fn click(app: *App, down: bool) std.mem.Allocator.Error!void {
    try app.events.append(app.gpa, .{ .time_ns = 0, .kind = .{ .key = .{ .key = .mouse1, .down = down } } });
}

/// `inner`, placed in `outer`, in the world.
fn within(outer: Pose, inner: Pose) Pose {
    return .{ .position = outer.apply(inner.position), .rotation = inner.rotation.mul(outer.rotation).normalized() };
}

fn forwardOf(pose: Pose) Vec3 {
    return pose.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
}

fn number(cvars: *const core.CvarRegistry, name: []const u8) f32 {
    return @floatCast(cvars.get(name).?.value.floating);
}

const Command = core.CommandRegistry;

fn cmdRecenter(_: *Command, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) Command.RunError!void {
    const game: *Vr = @ptrCast(@alignCast(ctx.?));
    const frame = game.frame orelse return;
    game.body.recenter(frame.head);
    game.belt.recenter();
    game.shown.?.recenterUi();
}

/// As Escape does, whichever screen is open.
fn cmdMenu(_: *Command, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) Command.RunError!void {
    const app: *App = @ptrCast(@alignCast(ctx.?));
    for ([_]bool{ true, false }) |down| {
        try app.events.append(app.gpa, .{ .time_ns = 0, .kind = .{ .key = .{ .key = .escape, .down = down } } });
    }
}

fn cmdNextWeapon(_: *Command, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) Command.RunError!void {
    const game: *Vr = @ptrCast(@alignCast(ctx.?));
    game.weapon_step = .next;
}

fn cmdPreviousWeapon(_: *Command, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) Command.RunError!void {
    const game: *Vr = @ptrCast(@alignCast(ctx.?));
    game.weapon_step = .previous;
}

const testing = std.testing;

test "moving goes where the head looks, whatever the weapon points at" {
    const look_yaw = 0.8;
    for ([_]f32{ 0, 1.3, -2.5 }) |aim_yaw| {
        const moved = turnedMove(.{ 0.5, 0.5 }, look_yaw - aim_yaw);
        const wish = sim.PlayerMover.wishVelocity(.{
            .side = InputCommand.axisFromFloat(moved[0]),
            .forward = InputCommand.axisFromFloat(moved[1]),
            .yaw = InputCommand.yawFromRadians(aim_yaw),
        }, &.{}, 1);
        // Ahead and right by as much is an eighth of a turn right of the look.
        const expected: Vec3 = .{ .x = @sin(look_yaw + std.math.pi / 4.0), .y = 0, .z = @cos(look_yaw + std.math.pi / 4.0) };
        try testing.expectApproxEqAbs(1, expected.dot(wish.dir), 1e-3);
    }
    const fast = turnedMove(.{ 1, 1 }, 0.3);
    try testing.expectApproxEqAbs(1, fast[0] * fast[0] + fast[1] * fast[1], 1e-5);
}

test "the stick goes round the weapons carried, past empty slots" {
    var weapon: sim.WeaponState = .{ .held = 0 };
    weapon.first.weapon = 1;
    weapon.third.weapon = 2;
    try testing.expectEqual(2, nextSlot(weapon, 1));
    try testing.expectEqual(2, nextSlot(weapon, slots - 1));
    weapon.held = 2;
    try testing.expectEqual(0, nextSlot(weapon, 1));
    weapon.third.weapon = 0;
    weapon.held = 0;
    try testing.expectEqual(0, nextSlot(weapon, 1));
}

test {
    _ = Belt;
    _ = Swing;
    _ = Throwing;
    _ = Body;
    _ = Buttons;
}
