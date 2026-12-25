//! Plays a movement technique with the player's own keys and view, for them to
//! watch from their own eyes: `technique_play`. In singleplayer only, as it may
//! put the player at the technique's place on the map and slow time down.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const HopMeter = @import("HopMeter.zig");
const LocalServer = @import("LocalServer.zig");

const InputCommand = sim.InputCommand;
const Kind = sim.Technique.Kind;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Plain data; commands keep a pointer to it, so it must not move. Main thread only.
pub const TechniqueDemo = @This();

/// Class of the map entities that mark where techniques start, facing the way they go.
pub const place_class = "technique_place";

const time_cvar = "technique_time_multiplier";
/// How long the player stands still first, s, to see where they are.
const settle_seconds = 0.6;
/// Longest wait for the player to stand in place, s.
const place_seconds_max = 3;
/// How long the techniques that go on and on are played, s.
const strafe_seconds = 3;
/// Longest any technique may take, s.
const play_seconds_max = 8;
/// How long the player stands after the last landing before the demo is over, s.
const landed_seconds_min = 0.4;
/// How long what happened stays on screen afterwards, s of real time.
const shown_after_seconds = 8;
/// How long Ctrl and the wheel stay lit at least, s of real time; a notch lasts one tick.
const lit_seconds_min = 0.12;
/// Low air acceleration cannot follow a faster view turn, rad/s.
const slow_turn_speed = std.math.degreesToRadians(200);
/// Air acceleration below which `slow_turn_speed` is used.
const slow_turn_air_acceleration = 50;
/// How far the run-up of a long jump turns from the first view to the jump's course, rad.
const run_up_turn = std.math.degreesToRadians(137);

const Request = struct { kind: Kind, air_acceleration: f32 };

pub const Stage = enum {
    idle,
    /// Standing at the technique's place.
    placing,
    /// Running straight up to full speed.
    running_up,
    playing,
    /// Over; what happened still shows.
    over,
};

/// What the display shows as pressed.
pub const Key = enum { forward, left, back, right, crouch, jump_notch, crouch_notch };

/// What `technique_play` asked for, until the next frame.
pending: ?Request = null,
stage: Stage = .idle,
request: Request = undefined,
technique: sim.Technique = undefined,
/// Where the technique starts, or null to start where the player is.
start: ?Vec3 = null,
/// The way it goes, rad.
course: f32 = 0,
/// Game time in this stage, s, and since the player last moved in it.
stage_seconds: f32 = 0,
still_seconds: f32 = 0,
/// Where the view pointed on the last two ticks, rad.
yaw: f32 = 0,
previous_yaw: f32 = 0,
/// The player has let go of the keys they walked up with, so the next stops the demo.
keys_let_go: bool = false,
hops: HopMeter = .{},
/// The keys of the last tick.
pressed: std.EnumSet(Key) = .empty,
/// Real time each key still shows as pressed after it was let go, s.
linger: std.EnumArray(Key, f32) = .initFill(0),
/// Real time since the demo was over, s.
over_seconds: f32 = 0,

/// Registers `technique_time_multiplier`.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = time_cvar,
        .description = "How fast time runs while technique_play plays a movement technique; 1 is real time",
        .flags = .initOne(.client),
        .default = .{ .floating = 0.5 },
        .min = 0.05,
        .max = 1,
        .step = 0.05,
    });
}

/// Registers `technique_play` and `technique_stop`.
pub fn registerCommands(demo: *TechniqueDemo, commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
    try commands.register(.{ .name = "technique_play", .description = "Watch a movement technique played with your own keys and view, at an air acceleration (sv_air_acceleration if none is given); moving stops it", .handler = cmdPlay, .ctx = demo });
    try commands.register(.{ .name = "technique_stop", .description = "Stop the technique technique_play plays", .handler = cmdStop, .ctx = demo });
}

fn cmdPlay(commands: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const demo: *TechniqueDemo = @ptrCast(@alignCast(ctx.?));
    const range = commands.cvars.get("sv_air_acceleration").?;
    const kind = if (args.len == 1 or args.len == 2) std.meta.stringToEnum(Kind, args[0]) else null;
    const air_acceleration = if (args.len == 2) std.fmt.parseFloat(f64, args[1]) catch -1 else range.value.floating;
    if (kind == null or !(air_acceleration >= range.min.? and air_acceleration <= range.max.?)) {
        try out.writeAll("usage: technique_play <technique> [air acceleration], with one of these techniques:\n");
        for (std.enums.values(Kind)) |listed| try out.print("  {t}\n", .{listed});
        return;
    }
    demo.pending = .{ .kind = kind.?, .air_acceleration = @floatCast(air_acceleration) };
}

fn cmdStop(_: *core.CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const demo: *TechniqueDemo = @ptrCast(@alignCast(ctx.?));
    demo.pending = null;
    demo.stop();
}

/// Starts what was asked for, and keeps the server's rules as the demo needs them.
/// Call once a frame before the ticks. `local` is null on someone else's server.
pub fn update(demo: *TechniqueDemo, local: ?*LocalServer, session: *const netcode.ServerSession, map: core.map_format.Map, facing: f32) void {
    const server = local orelse {
        if (demo.pending != null) log.info(.client, "technique_play works in singleplayer only", .{});
        demo.pending = null;
        demo.stage = .idle;
        return;
    };
    if (demo.pending) |request| if (session.prediction != null) {
        demo.pending = null;
        demo.begin(request, map, facing);
        if (demo.start) |position| server.placePlayer(session.playerId().?, position);
    };
    server.air_acceleration_override = if (demo.isPlaying()) demo.request.air_acceleration else null;
}

fn begin(demo: *TechniqueDemo, request: Request, map: core.map_format.Map, facing: f32) void {
    const place = findPlace(map, request.kind);
    const course = if (place) |found| found.yaw else facing;
    demo.* = .{ .stage = .placing, .request = request, .start = if (place) |found| found.position else null, .course = course };
    const first_yaw = switch (request.kind) {
        .long_jump, .count_jump => course - run_up_turn,
        else => course,
    };
    demo.technique = .{ .kind = request.kind, .course = course, .yaw = first_yaw };
    if (request.air_acceleration < slow_turn_air_acceleration) demo.technique.turn_speed = slow_turn_speed;
    demo.yaw = first_yaw;
    demo.previous_yaw = first_yaw;
}

const Place = struct { position: Vec3, yaw: f32 };

/// Where `map` has `kind` start: a `technique_place` whose `techniques` names it.
fn findPlace(map: core.map_format.Map, kind: Kind) ?Place {
    const Properties = struct { techniques: []const u8 };
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), place_class)) continue;
        var buffer: [1024]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
        const properties = std.json.parseFromSliceLeaky(Properties, fixed.allocator(), map.string(entity.properties), .{ .ignore_unknown_fields = true }) catch {
            log.warn(.client, "a {s} of the map has no techniques property with text in it", .{place_class});
            continue;
        };
        var names = std.mem.tokenizeAny(u8, properties.techniques, " \t\n");
        while (names.next()) |name| if (std.mem.eql(u8, name, @tagName(kind))) {
            const forward = entity.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
            return .{ .position = entity.position, .yaw = std.math.atan2(forward.x, forward.z) };
        };
    }
    return null;
}

/// Ends the demo; what happened shows a little longer.
pub fn stop(demo: *TechniqueDemo) void {
    const played = demo.stage == .playing;
    if (!demo.isPlaying()) return;
    demo.stage = .over;
    demo.over_seconds = 0;
    demo.pressed = .empty;
    if (!played) return;
    log.info(.client, "{t} at air acceleration {d}: {d} hops, longest {d:.2} m, top speed {d:.1} m/s", .{ demo.request.kind, demo.request.air_acceleration, demo.hops.count, demo.hops.longest, demo.hops.top_speed });
}

/// Whether the demo has the player's keys and view.
pub fn isPlaying(demo: *const TechniqueDemo) bool {
    return demo.stage != .idle and demo.stage != .over;
}

/// Whether there is anything to show.
pub fn isShown(demo: *const TechniqueDemo) bool {
    return demo.stage != .idle;
}

/// How fast time is to run: slowed only while the technique itself is played.
pub fn timeMultiplier(demo: *const TechniqueDemo, cvars: *const core.CvarRegistry) f32 {
    return if (demo.stage == .playing) playMultiplier(cvars) else 1;
}

/// `technique_time_multiplier`.
pub fn playMultiplier(cvars: *const core.CvarRegistry) f32 {
    return @floatCast(cvars.get(time_cvar).?.value.floating);
}

/// Whether the display shows `key` as pressed.
pub fn isLit(demo: *const TechniqueDemo, key: Key) bool {
    return demo.pressed.contains(key) or demo.linger.get(key) > 0;
}

/// The view's yaw `alpha` (0 to 1) of the way from the last tick but one to the last, rad;
/// null while the player has it.
pub fn viewYaw(demo: *const TechniqueDemo, alpha: f32) ?f32 {
    if (!demo.isPlaying()) return null;
    return demo.previous_yaw + (demo.yaw - demo.previous_yaw) * alpha;
}

/// Where the view looks up or down, rad.
pub fn viewPitch(demo: *const TechniqueDemo) f32 {
    return std.math.degreesToRadians(@as(f32, switch (demo.request.kind) {
        .soft_landing => -35,
        // Down at the ledge.
        .edgebug => -60,
        .crouch_jump => -5,
        else => -12,
    }));
}

/// The command for the next tick: `own`, or the demo's while it plays. A key of the
/// player's that moves them stops the demo.
pub fn command(demo: *TechniqueDemo, session: *const netcode.ServerSession, own: InputCommand) InputCommand {
    if (!demo.isPlaying()) return own;
    const prediction = &(session.prediction orelse return own);
    if (!moves(own)) {
        demo.keys_let_go = true;
    } else if (demo.keys_let_go) {
        demo.stop();
        return own;
    }
    const seconds = session.tickSeconds().?;
    demo.stage_seconds += seconds;
    var mover = session.mover();
    mover.movers = null;
    mover.weapons = null;
    var next: InputCommand = switch (demo.stage) {
        .idle, .over => unreachable, // `isPlaying`
        .placing => demo.stand(prediction.current, session.movement.air_acceleration, seconds),
        .running_up => demo.runUp(mover, prediction.current),
        .playing => demo.play(mover, prediction.current, seconds),
    };
    demo.previous_yaw = demo.yaw;
    demo.yaw = demo.technique.yaw;
    next.yaw = InputCommand.yawFromRadians(demo.yaw);
    if (demo.stage == .playing) demo.light(next);
    return next;
}

/// Whether `own` has a key pressed that moves the player.
fn moves(own: InputCommand) bool {
    return own.forward != 0 or own.side != 0 or own.buttons.jump or own.buttons.crouch or own.presses.jump > 0 or own.presses.crouch > 0;
}

fn enter(demo: *TechniqueDemo, stage: Stage) void {
    demo.stage = stage;
    demo.stage_seconds = 0;
    demo.still_seconds = 0;
}

/// Waits until the player stands in place under the demo's rules.
fn stand(demo: *TechniqueDemo, state: sim.PlayerState, air_acceleration: f32, seconds: f32) InputCommand {
    const in_place = if (demo.start) |start| std.math.hypot(state.position.x - start.x, state.position.z - start.z) < 0.5 else true;
    const ready = in_place and state.on_ground and speedOf(state) < 0.1 and state.crouch_amount == 0 and air_acceleration == demo.request.air_acceleration;
    demo.still_seconds = if (ready) demo.still_seconds + seconds else 0;
    if (demo.still_seconds >= settle_seconds) {
        demo.enter(if (runsUpFirst(demo.request.kind)) .running_up else .playing);
    } else if (demo.stage_seconds > place_seconds_max) {
        log.warn(.client, "the player did not get to the place of {t}", .{demo.request.kind});
        demo.stop();
    }
    return .{};
}

/// Techniques played from full speed; the others have a run-up of their own.
fn runsUpFirst(kind: Kind) bool {
    return switch (kind) {
        .bunnyhop, .ground_strafe, .standup_ground_strafe, .bunnyhop_ground_strafe, .crouch_jump => true,
        .long_jump, .count_jump, .soft_landing, .edgebug, .surf => false,
    };
}

fn runUp(demo: *TechniqueDemo, mover: sim.PlayerMover, state: sim.PlayerState) InputCommand {
    if (speedOf(state) >= 0.98 * mover.params.ground_speed or demo.stage_seconds > place_seconds_max) demo.enter(.playing);
    return .{ .forward = 127 };
}

fn play(demo: *TechniqueDemo, mover: sim.PlayerMover, state: sim.PlayerState, seconds: f32) InputCommand {
    const next = demo.technique.next(mover, state);
    const goes_on = switch (demo.request.kind) {
        .bunnyhop, .ground_strafe, .standup_ground_strafe, .bunnyhop_ground_strafe => true,
        else => false,
    };
    const last_take_off: u32 = if (demo.request.kind == .count_jump) 2 else 1;
    const landed = !goes_on and state.on_ground and demo.technique.take_offs >= last_take_off;
    demo.still_seconds = if (landed) demo.still_seconds + seconds else 0;
    const hit_wall = goes_on and demo.stage_seconds > 0.5 and speedOf(state) < demo.hops.top_speed / 2;
    const seconds_max: f32 = if (goes_on) strafe_seconds else play_seconds_max;
    if (demo.still_seconds >= landed_seconds_min or hit_wall or demo.stage_seconds >= seconds_max) demo.stop();
    return if (landed) .{} else next;
}

fn speedOf(state: sim.PlayerState) f32 {
    return std.math.hypot(state.velocity.x, state.velocity.z);
}

/// Lights the keys `next` presses. A press that comes with its button is a wheel notch.
fn light(demo: *TechniqueDemo, next: InputCommand) void {
    demo.pressed = .init(.{
        .forward = next.forward > 0,
        .back = next.forward < 0,
        .left = next.side < 0,
        .right = next.side > 0,
        .crouch = next.buttons.crouch and next.presses.crouch == 0,
        .jump_notch = next.presses.jump > 0,
        .crouch_notch = next.presses.crouch > 0,
    });
    for ([_]Key{ .crouch, .jump_notch, .crouch_notch }) |key| {
        if (demo.pressed.contains(key)) demo.linger.set(key, lit_seconds_min);
    }
}

/// Measures the tick that led from `before` to `after`.
pub fn measure(demo: *TechniqueDemo, before: sim.PlayerState, after: sim.PlayerState) void {
    if (demo.stage == .playing) demo.hops.tick(before, after);
}

/// Moves what shows on by `seconds` of real time; call once a frame.
pub fn frame(demo: *TechniqueDemo, seconds: f32) void {
    for (&demo.linger.values) |*left| left.* = @max(left.* - seconds, 0);
    if (demo.stage != .over) return;
    demo.over_seconds += seconds;
    if (demo.over_seconds > shown_after_seconds) demo.stage = .idle;
}

const testing = std.testing;

/// A player alone on a floor, whose commands go through a demo.
const TestGame = struct {
    cvars: core.CvarRegistry,
    commands: core.CommandRegistry,
    map: sim.Map,
    local: LocalServer,
    session: netcode.ServerSession,
    demo: TechniqueDemo,
    out: std.Io.Writer.Discarding,
    now_ns: i64,

    fn init(game: *TestGame) !void {
        const net = @import("net");
        const gpa = testing.allocator;
        game.demo = .{};
        game.out = .init(&.{});
        game.now_ns = 0;
        game.cvars = .init(gpa);
        errdefer game.cvars.deinit();
        try game.cvars.registerEngineCvars();
        try sim.MovementParams.registerCvars(&game.cvars, .{});
        try net.net_cvars.registerShared(&game.cvars);
        try net.net_cvars.registerClient(&game.cvars);
        try netcode.netcode_cvars.registerClient(&game.cvars);
        try @import("modules").ServerScripts.registerCvars(&game.cvars);
        try @import("game_server").sky_cvars.register(&game.cvars);
        try @import("game_server").ground_fog_cvar.register(&game.cvars);
        try registerCvars(&game.cvars);
        game.commands = .init(gpa, &game.cvars);
        errdefer game.commands.deinit();
        try game.demo.registerCommands(&game.commands);
        game.map = try .flatFloor(gpa, 64);
        errdefer game.map.deinit();
        try game.local.init(gpa, testing.io, &game.map, .zero, &game.cvars, &.{});
        errdefer game.local.deinit();
        game.session = try .init(gpa, testing.io, game.local.client_end.transport(), game.local.server_end.address, game.local.identity(), &game.map.collision, .zero, .{});
        for (0..64) |_| try game.tick(.{});
    }

    fn deinit(game: *TestGame) void {
        game.session.deinit();
        game.local.deinit();
        game.map.deinit();
        game.commands.deinit();
        game.cvars.deinit();
    }

    fn state(game: *const TestGame) sim.PlayerState {
        const prediction = game.session.prediction orelse return .{};
        return prediction.current;
    }

    fn tick(game: *TestGame, own: InputCommand) !void {
        game.demo.update(&game.local, &game.session, game.map.data, 0);
        try game.local.applyCvars(&game.cvars);
        const now: std.Io.Timestamp = .{ .nanoseconds = game.now_ns };
        try game.local.step(now);
        try game.session.receive(now);
        const next = game.demo.command(&game.session, own);
        const before = game.state();
        try game.session.tick(now, next);
        game.demo.measure(before, game.state());
        game.now_ns += std.time.ns_per_s / 128;
    }

    /// Plays `line` from the middle of the floor to its end.
    fn play(game: *TestGame, line: []const u8) !void {
        game.local.placePlayer(game.session.playerId().?, .zero);
        for (0..64) |_| try game.tick(.{});
        game.commands.execute(line, &game.out.writer);
        for (0..128 * 15) |_| {
            try game.tick(.{});
            if (!game.demo.isPlaying()) return;
        }
        return error.DemoNeverEnds;
    }
};

test "each technique for flat ground plays to its end, under its own air acceleration, and says what it did" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    const Wanted = struct { line: []const u8, hops: u32, longest: f32, top_speed: f32 };
    for ([_]Wanted{
        .{ .line = "technique_play bunnyhop 10", .hops = 3, .longest = 5, .top_speed = 9.5 },
        .{ .line = "technique_play bunnyhop 100", .hops = 3, .longest = 8, .top_speed = 15 },
        .{ .line = "technique_play standup_ground_strafe 100", .hops = 8, .longest = 4, .top_speed = 14 },
        .{ .line = "technique_play bunnyhop_ground_strafe 100", .hops = 6, .longest = 7, .top_speed = 14 },
        .{ .line = "technique_play long_jump 10", .hops = 1, .longest = 5.1, .top_speed = 7 },
        .{ .line = "technique_play count_jump 100", .hops = 2, .longest = 6.3, .top_speed = 8 },
    }) |wanted| {
        try game.play(wanted.line);
        errdefer std.debug.print("{s}: {d} hops, longest {d:.2} m, top {d:.1} m/s, course {d:.3}\n", .{ wanted.line, game.demo.hops.count, game.demo.hops.longest, game.demo.hops.top_speed, game.demo.technique.course });
        try testing.expect(game.demo.hops.count >= wanted.hops);
        try testing.expect(game.demo.hops.longest > wanted.longest);
        try testing.expect(game.demo.hops.top_speed > wanted.top_speed);
        // A long jump turns into the way it is meant to go.
        try testing.expectApproxEqAbs(0, @mod(game.demo.technique.course + std.math.pi, std.math.tau) - std.math.pi, 0.1);
    }
}

test "the demo borrows the air acceleration, gives it back, and stops at a movement key pressed anew" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    const forward: InputCommand = .{ .forward = 127 };
    game.commands.execute("technique_play bunnyhop 100", &game.out.writer);
    // The key they walked up with is still down.
    for (0..32) |_| try game.tick(forward);
    try testing.expect(game.demo.isPlaying());
    for (0..256) |_| try game.tick(.{});
    try testing.expectEqual(.playing, game.demo.stage);
    try testing.expectEqual(100, game.session.movement.air_acceleration);
    try testing.expectEqual(10, game.cvars.get("sv_air_acceleration").?.value.floating);
    try testing.expectApproxEqAbs(0.5, game.demo.timeMultiplier(&game.cvars), 1e-6);
    try game.tick(forward);
    try testing.expect(!game.demo.isPlaying());
    try testing.expectEqual(1, game.demo.timeMultiplier(&game.cvars));
    for (0..16) |_| try game.tick(forward);
    try testing.expectEqual(10, game.session.movement.air_acceleration);
}

test "a technique or an air acceleration that does not exist starts nothing" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    for ([_][]const u8{ "technique_play", "technique_play moonwalk", "technique_play surf fast", "technique_play surf -1", "technique_play surf 1 2" }) |line| {
        game.commands.execute(line, &game.out.writer);
        try testing.expectEqual(null, game.demo.pending);
    }
}
