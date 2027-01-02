//! The simulation state: entities, the tick counter, and player slots,
//! advanced one fixed step at a time.

const std = @import("std");
const Entity = @import("ecs").Entity;
const InputCommand = @import("InputCommand.zig").InputCommand;
const HandUse = @import("HandUse.zig").HandUse;
const components = @import("components.zig");
const Event = @import("events.zig").Event;
const EventRecord = @import("events.zig").Record;
const CollisionWorld = @import("physics").CollisionWorld;
const BodyId = CollisionWorld.BodyId;
const MovementParams = @import("MovementParams.zig");
const Sky = @import("Sky.zig").Sky;
const Weather = @import("Weather.zig").Weather;
const Snow = @import("snow/Snow.zig");
const SnowPrint = @import("snow/SnowPrint.zig").SnowPrint;
const SnowPrints = @import("snow/SnowPrints.zig");
const SnowTrail = @import("snow/SnowTrail.zig");
const MoverPlough = @import("snow/MoverPlough.zig");
const BlastWays = @import("snow/BlastWays.zig");
const Slides = @import("snow/Slides.zig");
const slabs = @import("snow/slabs.zig");
const surf = @import("snow/surf.zig");
const ground_shake = @import("snow/ground_shake.zig");
const thrown_clods = @import("snow/thrown_clods.zig");
const Footsteps = @import("snow/Footsteps.zig");
const HeatClasses = @import("snow/HeatClasses.zig");
const Map = @import("Map.zig");
const Areas = @import("Areas.zig");
const EffectPlay = @import("EffectPlay.zig").EffectPlay;
const EntityBox = @import("EntityBox.zig");
const MapEntities = @import("MapEntities.zig");
const Movers = @import("Movers.zig");
const crouch = @import("movement/crouch.zig");
const ground_checks = @import("movement/ground.zig");
const riding = @import("movement/riding.zig");
const use_target = @import("use.zig");
const core = @import("core");
const Pose = core.math.Pose;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const PlayerMover = @import("movement/PlayerMover.zig");
const PlayerState = @import("movement/PlayerState.zig").PlayerState;
const WeaponSet = @import("weapons/WeaponSet.zig");
const firing = @import("weapons/firing.zig");
const Bodies = @import("bodies/Bodies.zig");
const BodySet = @import("bodies/BodySet.zig");
const BodyState = @import("bodies/BodyState.zig").BodyState;

/// Owns its ECS and player slots; free with `deinit`. Never reads
/// wall-clock time: the caller decides when a tick is due. Not thread-safe.
pub const World = @This();

/// The ECS over the simulation's components.
pub const Ecs = @import("ecs").Ecs(components.Components);

pub const PlayerId = components.PlayerId;

/// How near a mover that opens on touch a player pushing toward it must be, m.
const touch_distance = 0.05;
/// The most movers looked at for one player's touch in a tick.
const touched_max = 8;

/// Server-chosen settings, fixed for the world's lifetime.
pub const Config = struct {
    /// Fixed steps per second; nonzero.
    tick_rate_hz: u32 = 128,
    /// Player slots; nonzero, at most `max_player_limit`.
    max_players: u16 = 32,
    /// Movement rules for every player.
    movement: MovementParams = .{},
    /// The sky at the start.
    sky: Sky = .{},
    /// The weather at the start.
    weather: Weather = .{},
    /// How snow lies on the ground.
    snow: Snow.Params = .{},
    /// What the map's surfaces are like, for the snow on them; see `HeatClasses.of`.
    heat_classes: HeatClasses = .{},
    /// The map's movers, or null when it has none.
    movers: ?Movers.Source = null,
    /// What is placed in the map, which must outlive the world.
    map_entities: MapEntities = .{},
    /// The map's ladders, which must outlive the world.
    ladders: []const EntityBox = &.{},
    /// Where players start and respawn; not empty, and must outlive the world.
    spawns: []const Map.Spawn = &Map.origin_spawn,
    /// The map geometry physics bodies collide with, which must outlive the
    /// world, or null for a world that never has any.
    body_collision: ?*const CollisionWorld = null,
};

/// The most player slots a world can have, set by the width of `PlayerId`.
pub const max_player_limit = std.math.maxInt(PlayerId);

/// A connected player.
pub const Player = struct {
    /// The entity this player controls.
    entity: Entity,
    /// The command applied on the latest tick.
    input: InputCommand = .{},
    /// While their hand closes to take something up, what `WeaponState.taken` was as it began.
    grabs_since: ?u8 = null,
    /// It holds something it made ready to go off.
    primed: bool = false,
    /// How far their view was kicked up as they fired last, by the shots before that one, deg.
    shot_recoil_degrees: f32 = 0,
    footsteps: Footsteps = .{},
    /// What each foot drags through the snow, right first.
    foot_trails: [2]SnowTrail = @splat(.{}),
    /// What they scrape off a ramp they surf along.
    surf_trail: SnowTrail = .{},
};

gpa: std.mem.Allocator,
ecs: Ecs,
/// Ticks advanced so far; the next `tick` runs tick number `tick_count`.
/// Wraps after 2^32 ticks (about 388 days at 128 Hz).
tick_count: u32 = 0,
tick_rate_hz: u32,
/// Movement rules every player moves by; changes apply from the next tick.
movement: MovementParams,
/// The sky over the map; game modes change it, and the server sends it on.
sky: Sky,
/// The weather over the map; game modes change it. Read it with `currentWeather`.
weather: Weather,
/// What the server operator has in place of `weather`, or null.
weather_override: ?Weather = null,
/// The snow on the ground, by the weather there is. The first tick lays what
/// lies when the map starts, as until then the operator can say how much.
snow: Snow,
snow_started: bool = false,
/// What was pressed into it. Add with `pressSnow`.
snow_prints: SnowPrints = .{},
/// Blasts whose clods the next tick throws; those past the last throw none.
throwing: [throwing_max]Throwing = undefined,
throwing_count: usize = 0,
/// Clods in the air; more are left out.
flying: [flying_max]FlyingClod = undefined,
flying_count: usize = 0,
slides: Slides = .{},
/// How it behaves; the map's.
snow_params: Snow.Params,
/// What the server operator has in place of `snow_params`, or null.
snow_params_override: ?Snow.Params = null,
/// Every weapon on this server; empty until a module brings a `weapons.zon`.
weapons: WeaponSet = .{},
/// Every kind of physics body on this server; empty until a module brings
/// a `bodies.zon`.
body_kinds: BodySet = .{},
/// How fast a hand in a headset can throw, m/s.
throw_speed_max: f32 = 30,
/// How fast a weapon dropped by a button flies, m/s, at a tap and held down as long as it counts.
drop_speed: f32 = 8,
drop_speed_max: f32 = 11,
/// What `playEffect` was asked for since the server last sent them on; more are left out.
effects: [effects_max]EffectPlay = undefined,
effects_count: usize = 0,
/// The map geometry, or null when the world was given none.
map_collision: ?*const CollisionWorld = null,
/// The physics bodies, or null when the world was given no `body_collision`.
bodies: ?Bodies = null,
/// Where players start and respawn; not empty. Borrowed.
spawns: []const Map.Spawn,
/// The entry of `spawns` the next player tries first.
next_spawn: usize = 0,
/// One entry per slot, indexed by `PlayerId`; null when the slot is free.
players: []?Player,
/// The map's movers, or null when it has none.
movers: ?Movers = null,
/// The entity replicating each mover's state, indexed like `Movers.states`.
mover_entities: []Entity = &.{},
/// What each mover does to the snow it moves through, indexed like `Movers.states`.
ploughs: []MoverPlough = &.{},
/// What is placed in the map. Borrowed.
map_entities: MapEntities,
/// The map's ladders. Borrowed.
ladders: []const EntityBox,
/// The boxes of `map_entities`, and who is in them.
areas: Areas,
/// What happened since the last `clearEvents`, oldest first. Its capacity
/// always covers one `player_left` per player present, so `removePlayer`
/// cannot fail.
events: std.ArrayList(EventRecord) = .empty,

/// An empty world with `config.max_players` free slots.
pub fn init(gpa: std.mem.Allocator, config: Config) std.mem.Allocator.Error!World {
    var world = try initPlayers(gpa, config);
    errdefer world.deinit();
    world.map_collision = config.body_collision;
    if (config.body_collision) |collision| world.bodies = try .init(gpa, collision, config.movers, config.movement.gravity);
    const source = config.movers orelse return world;
    world.movers = try .init(gpa, source, world.tickSeconds());
    world.mover_entities = try gpa.alloc(Entity, source.definitions.len);
    world.ploughs = try gpa.alloc(MoverPlough, source.definitions.len);
    for (world.ploughs, source.definitions) |*plough, definition| {
        plough.* = if (source.collision_vertices.len == 0) .{} else .init(definition.start, source.collision_vertices[definition.first_collision_vertex..][0..definition.collision_vertex_count]);
    }
    for (world.mover_entities, world.movers.?.states) |*entity, state| {
        entity.* = world.ecs.create() catch return error.OutOfMemory;
        world.ecs.add(entity.*, .mover, state) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StaleEntity => unreachable, // just created
        };
    }
    return world;
}

/// The weather there is, which the server sends to its clients.
pub fn currentWeather(world: *const World) Weather {
    return world.weather_override orelse world.weather;
}

fn sunshine(world: *const World) Vec3 {
    const weather = world.currentWeather();
    return sunshineUnder(&world.sky, &weather);
}

/// The sun's light that melts and dries what it shines on: none where clouds cover the whole sky.
fn sunshineUnder(sky: *const Sky, weather: *const Weather) Vec3 {
    return sky.sunshine().scale(1 - weather.cloudCover());
}

fn initPlayers(gpa: std.mem.Allocator, config: Config) std.mem.Allocator.Error!World {
    std.debug.assert(config.tick_rate_hz > 0);
    std.debug.assert(config.max_players > 0 and config.max_players <= max_player_limit);
    std.debug.assert(config.spawns.len > 0);
    var areas: Areas = try .init(gpa, config.map_entities, config.max_players);
    errdefer areas.deinit();
    const players = try gpa.alloc(?Player, config.max_players);
    @memset(players, null);
    return .{
        .gpa = gpa,
        .ecs = .init(gpa),
        .tick_rate_hz = config.tick_rate_hz,
        .movement = config.movement,
        .sky = config.sky,
        .weather = config.weather,
        .snow = .init(config.heat_classes, config.snow, config.weather, sunshineUnder(&config.sky, &config.weather)),
        .snow_params = config.snow,
        .spawns = config.spawns,
        .map_entities = config.map_entities,
        .ladders = config.ladders,
        .areas = areas,
        .players = players,
    };
}

pub fn deinit(world: *World) void {
    if (world.bodies) |*bodies| bodies.deinit();
    if (world.movers) |*movers| movers.deinit();
    world.gpa.free(world.mover_entities);
    world.gpa.free(world.ploughs);
    world.areas.deinit();
    world.snow_prints.deinit(world.gpa);
    world.ecs.deinit();
    world.gpa.free(world.players);
    world.events.deinit(world.gpa);
}

/// Forgets the events recorded so far; call once they have been handled.
pub fn clearEvents(world: *World) void {
    world.events.clearRetainingCapacity();
}

/// Length of one tick in seconds.
pub fn tickSeconds(world: *const World) f32 {
    return 1 / @as(f32, @floatFromInt(world.tick_rate_hz));
}

/// Takes the lowest free player slot and creates the player's entity, with
/// its `player_state` airborne at the spawn from `takeSpawn`. Records
/// `player_joined`.
pub fn addPlayer(world: *World) (Ecs.AddError || std.mem.Allocator.Error || error{WorldFull})!PlayerId {
    const id: PlayerId = for (world.players, 0..) |player, i| {
        if (player == null) break @intCast(i);
    } else return error.WorldFull;
    try world.events.ensureTotalCapacity(world.gpa, world.events.items.len + world.playerCount() + 2);
    const entity = try world.ecs.create();
    errdefer world.ecs.destroy(entity);
    try world.ecs.add(entity, .player, id);
    try world.ecs.add(entity, .player_state, .{ .position = world.takeSpawn().position });
    world.players[id] = .{ .entity = entity };
    world.record(.{ .player_joined = .{ .player = id, .entity = entity } });
    return id;
}

/// Frees the slot and destroys its entity, recording `player_left`;
/// nothing happens for a free slot.
pub fn removePlayer(world: *World, id: PlayerId) void {
    const player = world.players[id] orelse return;
    world.noticeIn(id, null, .zero);
    world.ecs.destroy(player.entity);
    world.players[id] = null;
    world.record(.{ .player_left = .{ .player = id } });
}

/// Players in the world now.
pub fn playerCount(world: *const World) usize {
    var count: usize = 0;
    for (world.players) |player| count += @intFromBool(player != null);
    return count;
}

/// Appends into the room `addPlayer` reserved.
fn record(world: *World, event: Event) void {
    world.events.appendAssumeCapacity(.{ .tick = world.tick_count, .event = event });
}

/// Appends an event that `addPlayer`'s room does not cover, keeping that
/// room; out of memory drops it, since `tick` cannot fail.
pub fn recordExtra(world: *World, event: Event) void {
    world.events.ensureUnusedCapacity(world.gpa, world.playerCount() + 1) catch {
        core.log.warn(.sim, "out of memory: dropped an event", .{});
        return;
    };
    world.record(event);
}

/// `id`'s state, or null for a free slot.
pub fn playerState(world: *World, id: PlayerId) ?*PlayerState {
    const player = world.players[id] orelse return null;
    return world.ecs.get(player.entity, .player_state).?; // `addPlayer` always adds it
}

/// Kills `id`, which must be a living player, recording `player_died`.
/// `killer` is a slot, or -1 for none.
pub fn kill(world: *World, id: PlayerId, killer: i32) void {
    const state = world.playerState(id).?;
    state.dead = true;
    state.health = 0;
    state.velocity = .zero;
    world.recordExtra(.{ .player_died = .{ .player = id, .killer = killer } });
}

/// Brings `id` back at the spawn from `takeSpawn` with full health, recording
/// `player_spawned`. What they carry is up to the modules.
pub fn respawn(world: *World, id: PlayerId) void {
    const state = world.playerState(id).?;
    state.* = .{ .position = world.takeSpawn().position, .weapon = state.weapon };
    world.recordExtra(.{ .player_spawned = .{ .player = id } });
}

/// The next of `spawns` in turn that no living player stands on, or just the
/// next when all are taken.
fn takeSpawn(world: *World) Map.Spawn {
    const first = world.next_spawn;
    for (0..world.spawns.len) |offset| {
        const index = (first + offset) % world.spawns.len;
        if (world.spawnTaken(world.spawns[index])) continue;
        world.next_spawn = (index + 1) % world.spawns.len;
        return world.spawns[index];
    }
    world.next_spawn = (first + 1) % world.spawns.len;
    return world.spawns[first];
}

fn spawnTaken(world: *World, spawn: Map.Spawn) bool {
    const standing = crouch.box(&world.movement, 0).half_extents.scale(2);
    for (world.players, 0..) |slot, i| {
        if (slot == null) continue;
        const state = world.playerState(@intCast(i)).?; // the slot is taken
        if (state.dead) continue;
        const offset = state.position.sub(spawn.position);
        if (@abs(offset.x) < standing.x and @abs(offset.y) < standing.y and @abs(offset.z) < standing.z) return true;
    }
    return false;
}

/// Takes mover `index` out of the world until `restoreMover`.
pub fn breakMover(world: *World, index: usize) void {
    const movers = &world.movers.?; // `index` is of one
    if (movers.states[index].broken) return;
    movers.breakMover(index);
    world.recordExtra(.{ .mover_broken = .{ .mover = @intCast(index) } });
}

/// Brings the broken mover `index` back whole, at rest where it broke. Returns
/// false, leaving it broken, while a living player is in its place.
pub fn restoreMover(world: *World, index: usize) bool {
    const movers = &world.movers.?; // `index` is of one
    if (!movers.states[index].broken) return true;
    const id: BodyId = @fromBackingInt(@intCast(index));
    movers.collision.setBodyPose(id, movers.pose(index, world.tick_count));
    movers.collision.setBodyEnabled(id, true);
    for (world.players, 0..) |slot, i| {
        if (slot == null) continue;
        const state = world.playerState(@intCast(i)).?; // the slot is taken
        if (state.dead) continue;
        if (movers.collision.overlapsBody(id, crouch.box(&world.movement, state.crouch_amount), state.position)) {
            movers.collision.setBodyEnabled(id, false);
            return false;
        }
    }
    movers.states[index].broken = false;
    return true;
}

/// Advances one fixed step. `inputs[id]` is player `id`'s command for this
/// tick, or null when none arrived; its length must equal `players.len`.
/// A player without a command keeps holding the previous command's buttons
/// and axes, but its presses are not repeated. Inputs for free slots are
/// ignored. Players move against `collision`, the map's geometry. A player
/// that newly holds use sets off the door or elevator in reach or underfoot, one
/// that moves into a mover that opens on touch sets off that one,
/// and a mover that would crush a player against something is blocked first.
pub fn tick(world: *World, inputs: []const ?InputCommand, collision: *const CollisionWorld) void {
    std.debug.assert(inputs.len == world.players.len);
    const mover: PlayerMover = .{
        .params = &world.movement,
        .collision = collision,
        .tick_seconds = world.tickSeconds(),
        .movers = if (world.movers) |*movers| movers else null,
        .weapons = &world.weapons,
        .ladders = world.ladders,
    };
    if (world.movers) |*movers| {
        for (0..movers.states.len) |i| {
            const at_far_end = movers.arrivedAt(i, world.tick_count) orelse continue;
            world.recordExtra(.{ .mover_arrived = .{ .mover = @intCast(i), .at_far_end = at_far_end } });
        }
        movers.advance(world.tick_count);
        movers.place(world.tick_count);
    }
    for (world.players, inputs, 0..) |*slot, input, i| {
        if (slot.*) |*player| {
            const was_using = player.input.buttons.use;
            player.input = input orelse repeated(player.input);
            player.input.tick = world.tick_count;
            const taken = world.ecs.get(player.entity, .player_state).?.weapon.taken; // `addPlayer` always adds it
            player.grabs_since = if (player.input.hand.kind == .grabs) player.grabs_since orelse taken else null;
            if (player.input.buttons.use and !was_using) world.use(@intCast(i), player.*, collision);
            world.touchMovers(player.*, collision);
        }
    }
    mover.placeFor(world.tick_count);
    if (world.movers != null) world.blockMovers(mover);
    for (world.players, 0..) |slot, i| {
        if (slot) |player| {
            const id: PlayerId = @intCast(i);
            const state = world.ecs.get(player.entity, .player_state).?; // `addPlayer` always adds it
            var before = state.weapon;
            state.* = mover.step(state.*, player.input);
            if (state.weapon.shots_fired != before.shots_fired) {
                world.players[i].?.shot_recoil_degrees = before.recoil_degrees;
                world.recordExtra(.{ .player_fired = .{ .player = id } });
            }
            const holds_primed = player.input.hand.kind == .holds_primed;
            world.players[i].?.primed = holds_primed and (player.primed or firing.isThrowable(&state.weapon, &world.weapons));
            if (world.players[i].?.primed and !player.primed) world.recordExtra(.{ .player_primed = .{ .player = id } });
            if (player.grabs_since == state.weapon.taken and !state.dead) world.recordExtra(.{ .player_grabbed = .{ .player = id } });
            const held = before.carried(state.weapon.held).*;
            if (held.weapon != 0 and state.weapon.inHand().weapon == 0) {
                world.recordExtra(.{ .weapon_dropped = .{ .player = id, .weapon = held.weapon - 1, .magazine = held.magazine, .reserve = held.reserve } });
            }
            const box = crouch.box(&world.movement, state.crouch_amount);
            world.leavePrints(id, state, collision);
            world.noticeIn(id, if (state.dead) null else state.position.add(box.center), box.half_extents);
        }
    }
    world.syncMovers();
    world.ploughSnow(collision);
    if (world.bodies) |*bodies| {
        bodies.step(&world.ecs, if (world.movers) |*movers| movers else null, world.tick_count, world.tickSeconds(), world.movement.gravity);
        for (bodies.live.items) |*live| world.leaveTrail(&live.trail, world.ecs.get(live.entity, .body).?, collision); // `step` keeps only those that have one
    }
    world.slideSnow(collision);
    world.throwClods(collision);
    world.landClods();
    world.letSnow();
    world.tick_count +%= 1;
}

/// Lets the weather work on the snow, on the few ticks a second it needs.
fn letSnow(world: *World) void {
    const interval = @max(world.tick_rate_hz / Snow.steps_per_second, 1);
    if (world.tick_count % interval != 0) return;
    const params = world.currentSnowParams();
    if (!world.snow_started) {
        world.snow = .init(world.snow.classes, params, world.currentWeather(), world.sunshine());
        world.snow_started = true;
        return;
    }
    world.snow.step(params, world.currentWeather(), world.sunshine(), @as(f32, @floatFromInt(interval)) * world.tickSeconds());
    if (world.snow.cover.deepest() > 0) return;
    if (world.snow.cover.frostiest() > 0) world.snow_prints.melt() else world.snow_prints.clear();
}

fn currentSnowParams(world: *const World) Snow.Params {
    return world.snow_params_override orelse world.snow_params;
}

/// Has everyone see `effect` once.
pub fn playEffect(world: *World, effect: EffectPlay) void {
    if (world.effects_count == effects_max) return;
    world.effects[world.effects_count] = effect;
    world.effects_count += 1;
}

/// What a player's own hand does.
pub const HandState = struct {
    kind: HandUse.Kind,
    position: Vec3,
};

/// What the hand of `id` did with their latest command, not from behind a wall, whatever they claim.
/// Null when it did nothing, as for whoever plays without a headset.
pub fn handState(world: *World, id: PlayerId) ?HandState {
    const hand = (world.players[id] orelse return null).input.hand;
    if (!hand.isHand() or hand.kind == .rests) return null;
    return .{ .kind = hand.kind, .position = world.reachedBy(world.eyeOf(id), hand.offset()) };
}

/// How something sets off that a player lets go of.
pub const Release = struct {
    pose: Pose,
    /// m/s, the player's own movement left out.
    velocity: Vec3,
    /// radians/s about each axis of the world.
    spin: Vec3,
};

/// How what `id` lets go of with their latest command sets off: as their hand moved, but no faster than
/// `throw_speed_max`, or ahead of who has only a button for it. Null when they let go of nothing.
pub fn release(world: *World, id: PlayerId) ?Release {
    const input = (world.players[id] orelse return null).input;
    if (!input.hand.letsGo()) return null;
    const eye = world.eyeOf(id);
    if (input.hand.kind == .throws) {
        const ahead = input.viewDirection();
        const pitch: Quat = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, -InputCommand.pitchToRadians(input.pitch));
        const yaw: Quat = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, InputCommand.yawToRadians(input.yaw));
        const speed = std.math.lerp(world.drop_speed, @max(world.drop_speed, world.drop_speed_max), input.hand.strength());
        return .{
            .pose = .{ .position = world.reachedBy(eye, ahead.scale(drop_ahead).sub(.{ .x = 0, .y = drop_below, .z = 0 })), .rotation = pitch.mul(yaw).normalized() },
            .velocity = ahead.scale(speed),
            .spin = drop_spin,
        };
    }
    const claimed = input.hand.velocity();
    const velocity = claimed.scale(@min(1, world.throw_speed_max / @max(claimed.length(), 1e-3)));
    return .{
        .pose = .{ .position = world.reachedBy(eye, input.hand.offset()), .rotation = input.hand.rotation() },
        .velocity = velocity,
        .spin = tumbling(velocity),
    };
}

/// How what a hand throws at `velocity`, m/s, turns over, radians/s about each axis of the world.
pub fn tumbling(velocity: Vec3) Vec3 {
    const turns = Vec3.cross(.{ .x = 0, .y = 1, .z = 0 }, velocity).scale(1.0 / throwing_arm_length);
    return turns.scale(@min(1, tumble_speed_max / @max(turns.length(), tumble_speed_max)));
}

/// Where the eye of `id`, who must be there, is.
fn eyeOf(world: *World, id: PlayerId) Vec3 {
    const state = world.playerState(id).?;
    return state.position.add(.{ .x = 0, .y = crouch.eyeHeight(&world.movement, state.crouch_amount), .z = 0 });
}

fn reachedBy(world: *const World, eye: Vec3, offset: Vec3) Vec3 {
    return if (world.map_collision) |collision| handPosition(collision, eye, offset) else eye.add(offset);
}

/// Where shots and uses of `id`, who must be there, start: the eye, or the muzzle of what a hand aims.
pub fn aimOrigin(world: *World, id: PlayerId) Vec3 {
    const eye = world.eyeOf(id);
    const hand = world.players[id].?.input.hand;
    if (hand.kind != .aims) return eye;
    return if (world.map_collision) |collision| muzzlePosition(collision, eye, hand.offset()) else eye.add(hand.offset());
}

/// Where a muzzle `offset` from the eye at `eye` is, which no wall lies before and no arm is too short for.
pub fn muzzlePosition(collision: *const CollisionWorld, eye: Vec3, offset: Vec3) Vec3 {
    return reachedPosition(collision, eye, offset.scale(@min(1, muzzle_reach_max / @max(offset.length(), 1e-3))));
}

/// Where a hand `offset` from the eye at `eye` is: there, if an arm gets there straight or bent over, under, or round
/// an edge, and else as near to it as one does. Walls that stop only players do not stop it.
pub fn handPosition(collision: *const CollisionWorld, eye: Vec3, offset: Vec3) Vec3 {
    return awayFromWalls(collision, reachedPosition(collision, eye, offset));
}

fn reachedPosition(collision: *const CollisionWorld, eye: Vec3, offset: Vec3) Vec3 {
    const hand = eye.add(offset);
    var best = reachAlong(collision, eye, hand);
    const level: Vec3 = .{ .x = offset.x, .y = 0, .z = offset.z };
    const aside = Vec3.cross(.{ .x = 0, .y = 1, .z = 0 }, level.scale(elbow_aside / @max(level.length(), 1e-3)));
    const elbows = [_]Vec3{ eye.add(level), eye.add(.{ .x = 0, .y = offset.y, .z = 0 }), eye.add(aside), eye.sub(aside) };
    for (elbows) |elbow| {
        if (best.sub(hand).length() < reached_margin) break;
        const at = reachAlong(collision, eye, elbow);
        const end = if (at.sub(elbow).length() < reached_margin) reachAlong(collision, elbow, hand) else at;
        if (end.sub(hand).length() < best.sub(hand).length()) best = end;
    }
    return best;
}

/// `to`, or a little before what is in the way there from `from`.
fn reachAlong(collision: *const CollisionWorld, from: Vec3, to: Vec3) Vec3 {
    const way = to.sub(from);
    const hit = collision.castRay(from, way) orelse return to;
    return from.add(way.scale(@max(hit.fraction - wall_margin / @max(way.length(), wall_margin), 0)));
}

/// `hand` with room round it for what it holds.
fn awayFromWalls(collision: *const CollisionWorld, hand: Vec3) Vec3 {
    var free = hand;
    for ([_]Vec3{ .{ .x = 0, .y = -1, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0, .y = 0, .z = -1 } }) |way| {
        const hit = collision.castRay(free, way.scale(hand_radius)) orelse continue;
        free = free.sub(way.scale(hand_radius * (1 - hit.fraction)));
    }
    return free;
}

/// Makes `entity` a body of the kind at `kind` that sets off from `id` as `from` says, and with the player's own movement.
pub fn spawnThrown(world: *World, entity: Entity, kind: u8, id: PlayerId, from: *const Release) Ecs.AddError!void {
    const velocity = from.velocity.add(world.playerState(id).?.velocity);
    try world.bodies.?.spawn(&world.ecs, entity, kind, world.body_kinds.get(kind).?, from.pose, .{ .velocity = velocity, .spin = from.spin });
}

/// The body the hand of `id` closes round: the nearest within reach and not behind a wall, where it
/// is now or was since a little before they saw it, as what flies is past the hand by then.
pub fn bodyAtHand(world: *World, id: PlayerId) ?Entity {
    const bodies = if (world.bodies) |*bodies| bodies else return null;
    const hand = (world.handState(id) orelse return null).position;
    const back = @min(world.ticksBehind(id) + caught_early_ticks, Bodies.path_ticks);
    var nearest: f32 = std.math.inf(f32);
    var found: ?Entity = null;
    for (bodies.live.items) |live| {
        const state = world.ecs.get(live.entity, .body) orelse continue; // destroyed this tick
        const stats = &world.body_kinds.definitions[state.kind].stats;
        var way = stats.nearestPoint(.{ .position = state.position, .rotation = state.rotation }, hand).sub(hand);
        // Who just threw it does not take it back by the twitch of a finger.
        if (live.path.count >= Bodies.path_ticks) for (0..back) |ago| {
            const was = live.path.at(ago) orelse break;
            const then = stats.nearestPoint(.{ .position = was, .rotation = state.rotation }, hand).sub(hand);
            if (then.length() < way.length()) way = then;
        };
        const reach: f32 = if (state.velocity.length() > catch_speed_min) catch_reach else hand_reach;
        if (way.length() >= @min(nearest, reach)) continue;
        if (world.map_collision) |collision| if (collision.castRay(hand, way.scale(seen_share)) != null) continue;
        nearest = way.length();
        found = live.entity;
    }
    return found;
}

/// How many ticks before now `id` saw what they acted on with their latest command.
fn ticksBehind(world: *const World, id: PlayerId) usize {
    const input = world.players[id].?.input;
    const drawn_late = InputCommand.viewDelayToSeconds(input.view_delay) / world.tickSeconds();
    const behind = @as(f32, @floatFromInt(world.tick_count -| input.view_snapshot_tick)) + drawn_late;
    return @intFromFloat(std.math.clamp(@round(behind), 0, Bodies.path_ticks));
}

/// How far from the eye a muzzle can be, m: leaning over with an arm and a long gun stretched out.
const muzzle_reach_max = 1.7;
/// How far from a hand something lies that it can still close round, m.
pub const hand_reach = 0.25;
/// The same for what moves faster than this, m/s, and by how many ticks a hand may close too late for it.
const catch_reach = 0.35;
const catch_speed_min = 1.5;
const caught_early_ticks = 12;
/// How much of the way there has to be free: what lies on the ground may sink into it a little.
const seen_share = 0.8;
/// How far from the middle of its swing a hand is, m, by which what it throws tumbles.
const throwing_arm_length = 0.6;
/// radians/s.
const tumble_speed_max = 20;
const effects_max = 32;
/// Room left between a hand and a wall, m, and what a ray to one leaves.
const hand_radius = 0.05;
const wall_margin = 0.01;
/// This near to where it is to be, m, a hand is there.
const reached_margin = 0.005;
/// How far aside an elbow goes to reach round a corner, m.
const elbow_aside = 0.35;
/// Where from the eye what a button drops sets off, m, and how it turns, radians/s.
const drop_ahead = 0.35;
const drop_below = 0.25;
const drop_spin: Vec3 = .{ .x = 0, .y = 3, .z = 0 };
const throwing_max = 16;
/// So that which shots shake snow loose has nothing to do with what else their seed decides.
const shaking_salt = 0x5a1d_e5;
const flying_max = 512;

/// A blast that is to throw clods, and how much of the snow it is in there was to throw, 0 to 1.
const Throwing = struct { blast: SnowPrint, left: f32 };

const FlyingClod = struct {
    print: SnowPrint,
    /// The tick it comes down on.
    lands_on: u32,
};

/// Feet rest a little above or in what they stand on, m.
const ground_margin = 0.05;
/// What drags through the snow with a leg.
const foot_mass_kilograms = 5;

/// Presses `print` into the snow for all players to see, or takes snow away
/// or throws it up, whatever made it: the one way in for all that changes
/// snow in a place. Where there is no snow it does nothing, but that a ball takes off
/// frost, and it lasts until new snow fills it in or all melts. Its `fallen`, `frosted`, and `depth` are filled in here.
pub fn pressSnow(world: *World, print: SnowPrint) SnowPrint.Error!void {
    _ = try world.pressOrGrow(print, null);
}

/// The luck of the shot of `seed` for `shakeSnow`, 0 to 1; null for most, which shake no snow loose wherever they hit.
pub fn shakingRoll(world: *const World, seed: u64) ?f32 {
    var random: std.Random.DefaultPrng = .init(std.hash.int(seed ^ shaking_salt));
    const roll = random.random().float(f32);
    const most = slabs.loadMost(world.snow.cover.deepest()) / Slides.warm_holds;
    return if (roll < slabs.oddsUnder(world.currentSnowParams().slide_shot_chance, most)) roll else null;
}

/// Has a shot that hit at `at` shake loose what snow lies on a slope there, if that is deep enough for its `roll`, from
/// `shakingRoll`.
pub fn shakeSnow(world: *World, at: Vec3, roll: f32) void {
    world.slides.shakeByShot(at, world.currentSnowParams().slide_shot_chance, roll);
}

/// As `pressSnow`, but in place of the one at `grown`, which it is more of, if that is still there. Null where there is no snow.
fn pressOrGrow(world: *World, print: SnowPrint, grown: ?SnowPrints.Place) SnowPrint.Error!?SnowPrints.Place {
    try print.validate();
    const cover = &world.snow.cover;
    if (cover.deepest() == 0 and (!print.isBall() or cover.frostiest() == 0)) return null;
    var made = print;
    made.fallen = cover.fallen;
    made.frosted = cover.frosted;
    made.depth = cover.deepest();
    if (made.shape == .blast and made.depth > 0 and world.throwing_count < throwing_max) {
        var left: [SnowPrint.around.len]f32 = @splat(1);
        for (world.snow_prints.prints.items) |*other| if (other.shape == .blast) made.takeBlown(other, cover, &left);
        world.throwing[world.throwing_count] = .{ .blast = made, .left = SnowPrint.average(left) };
        world.throwing_count += 1;
    }
    if (made.shape == .blast and made.depth > 0) world.slides.shakeByBlast(made.position, made.half_width);
    if (grown) |place| if (world.snow_prints.grow(place, made)) |same| return same;
    return world.snow_prints.add(world.gpa, made);
}

/// Has the blasts of this tick throw clods and shake the snow over them.
fn throwClods(world: *World, collision: *const CollisionWorld) void {
    defer world.throwing_count = 0;
    var i: usize = 0;
    while (i < world.throwing_count) : (i += 1) {
        const thrown = &world.throwing[i];
        // That throws in turn, but shakes nothing, as it is under the open sky.
        if (ground_shake.above(collision, &thrown.blast)) |shaken| world.pressSnow(shaken) catch |err| core.log.warn(.sim, "a blast shakes nothing over it: {t}", .{err});
        const felt = thrown_clods.underBlast(collision, &thrown.blast) orelse continue;
        const clods: usize = @intFromFloat(@round(thrown.left * felt.force * thrown_clods.count));
        const seed = std.hash.int(@as(u64, world.tick_count) << 8 | i);
        const ways: BlastWays = .of(collision, felt.blast.position, felt.blast.half_width);
        for (0..clods) |index| {
            if (world.flying_count == flying_max) return;
            const landed = thrown_clods.land(collision, &felt.blast, &ways, index, seed) orelse continue;
            world.flying[world.flying_count] = .{
                .print = landed.print,
                .lands_on = world.tick_count +% @as(u32, @intFromFloat(landed.seconds / world.tickSeconds())),
            };
            world.flying_count += 1;
        }
    }
}

/// Lets snow come down from slopes, for all players to see.
fn slideSnow(world: *World, collision: *const CollisionWorld) void {
    const cover = &world.snow.cover;
    if (cover.deepest() == 0) {
        world.slides = .{};
        return;
    }
    const around: Slides.Around = .{
        .collision = collision,
        .cover = cover,
        .prints = &world.snow_prints,
        .temperature = world.currentWeather().temperature,
        .player = world.somePlayer(),
        .seconds = world.currentSnowParams().slide_seconds,
        .chain_chance = world.currentSnowParams().slide_chain_chance,
        .chain_seconds = world.currentSnowParams().slide_chain_seconds_max,
        .raggedness = .{ world.currentSnowParams().slide_raggedness_min, world.currentSnowParams().slide_raggedness_max },
    };
    world.slides.start(&around, world.tickSeconds());
    var buffer: [Slides.changes_max]Slides.Change = undefined;
    for (world.slides.step(&around, world.tickSeconds(), &buffer)) |change| switch (change) {
        .bared => |more| world.slides.placed(more.sliding, world.pressOrGrow(more.print, more.grown) catch null),
        .fell => |lump| {
            if (world.flying_count == flying_max) continue;
            world.flying[world.flying_count] = .{ .print = lump.print, .lands_on = world.tick_count +% @as(u32, @intFromFloat(lump.seconds / world.tickSeconds())) };
            world.flying_count += 1;
        },
    };
    world.slides.sweep();
}

/// Where one of the living players is, another one each tick; null without any.
fn somePlayer(world: *World) ?Vec3 {
    for (0..world.players.len) |i| {
        const id = (world.tick_count + i) % world.players.len;
        if (world.players[id] == null) continue;
        const state = world.playerState(@intCast(id)).?; // the slot is taken
        if (!state.dead) return state.position;
    }
    return null;
}

fn landClods(world: *World) void {
    var i: usize = 0;
    while (i < world.flying_count) {
        const clod = world.flying[i];
        if (world.tick_count < clod.lands_on) {
            i += 1;
            continue;
        }
        world.flying_count -= 1;
        world.flying[i] = world.flying[world.flying_count];
        world.pressSnow(clod.print) catch |err| core.log.warn(.sim, "a clod leaves nothing in the snow: {t}", .{err});
    }
}

fn leavePrints(world: *World, id: PlayerId, state: *const PlayerState, collision: *const CollisionWorld) void {
    const player = &world.players[id].?; // the caller has it
    if (state.dead) {
        player.footsteps = .{};
        player.foot_trails = @splat(.{});
        player.surf_trail = .{};
        return;
    }
    const params = world.currentSnowParams();
    const depth = world.snow.cover.deepest();
    const lead = if (depth > 0) world.footingAhead(state, collision) else null;
    const ground: Footsteps.Ground = .{
        .height = if (lead) |footing| footing.height else if (depth > 0 and state.on_ground) world.groundUnder(state.position, ground_margin, collision) else state.position.y,
        .ahead = if (lead) |footing| footing.ahead else 0,
        .snow_depth = depth,
        .lift = params.footstep_height,
    };
    const prints = player.footsteps.step(state, InputCommand.yawToRadians(player.input.yaw), ground, world.tickSeconds());
    // What moves keeps no snow, so it takes no prints.
    if (depth == 0 or state.ground_mover != 0 or !params.footprints) {
        player.foot_trails = @splat(.{});
        player.surf_trail = .{};
        return;
    }
    world.scrapeRamp(&player.surf_trail, state, params.footprint_depth, collision);
    for (prints.slice()) |foot| {
        var print = foot;
        print.share = @min(foot.share * params.footprint_depth, 1);
        world.pressSnow(print) catch |err| core.log.warn(.sim, "a footprint is left out: {t}", .{err});
    }
    for (&player.footsteps.swings, &player.foot_trails) |*swing, *trail| {
        if (swing.*) |*foot| world.dragFoot(trail, foot, params.footprint_depth, collision) else trail.* = .{};
    }
}

/// Has a player who surfs take the snow of the ramp along, `deeper` times as deep as by their speed.
fn scrapeRamp(world: *World, trail: *SnowTrail, state: *const PlayerState, deeper: f32, collision: *const CollisionWorld) void {
    const half_width = world.movement.player_width / 2;
    const surfed = if (state.on_ground) null else surf.thingOn(collision, state.position, state.velocity, half_width, ground_checks.walkableNormalY(&world.movement));
    var thing = surfed orelse {
        trail.* = .{};
        return;
    };
    thing.share = @min(thing.share * deeper, 1);
    world.markSnow(trail, &thing, collision);
}

/// Where the next foot of a player in `state` comes down; null where they do not go on ahead of them, as at a ledge or a wall.
fn footingAhead(world: *const World, state: *const PlayerState, collision: *const CollisionWorld) ?struct { height: f32, ahead: f32 } {
    const ahead = Footsteps.aheadOf(state);
    if (ahead == 0) return null;
    const over: Vec3 = .{ .x = 0, .y = world.movement.step_height_max + ground_margin, .z = 0 };
    const way = (Vec3{ .x = state.velocity.x, .y = 0, .z = state.velocity.z }).normalized().scale(ahead);
    const from = state.position.add(over);
    if (collision.castRay(from, way) != null) return null;
    const hit = collision.castRay(from.add(way), over.scale(-2)) orelse return null;
    return .{ .height = hit.point.y, .ahead = ahead };
}

/// Has a foot on its way take the snow along that is deeper than it is lifted.
fn dragFoot(world: *World, trail: *SnowTrail, swing: *const Footsteps.Swing, deeper: f32, collision: *const CollisionWorld) void {
    // The ground may go up or down on its way, as on stairs.
    const height = world.groundUnder(swing.position, world.movement.step_height_max, collision);
    world.markSnow(trail, &.{
        .foot = .{ .x = swing.position.x, .y = height + swing.height, .z = swing.position.z },
        .velocity = swing.velocity,
        .width = Footsteps.Swing.width,
        .length = Footsteps.Swing.length,
        .heading = swing.heading,
        .mass_kilograms = foot_mass_kilograms,
        .share = @min(swing.share * deeper, 1),
        .shape = .sole,
        // Players run all the time, so theirs are few.
        .detail = .{ .piece_most = 1.2, .bend_most = 0.03, .grows_by = 0.08 },
    }, collision);
}

/// Has movers push the snow aside that they move through.
fn ploughSnow(world: *World, collision: *const CollisionWorld) void {
    const movers = if (world.movers) |*movers| movers else return;
    if (world.snow.cover.deepest() == 0) return;
    for (world.ploughs, movers.states, 0..) |*plough, state, index| {
        for (plough.trails[0..plough.count], 0..) |*trail, lane| {
            const thing = (if (state.running and !state.broken) plough.thingAt(lane, movers, index, world.tick_count, world.tickSeconds()) else null) orelse {
                trail.* = .{};
                continue;
            };
            world.markSnow(trail, &thing, collision);
        }
    }
}

fn leaveTrail(world: *World, trail: *SnowTrail, body: *const BodyState, collision: *const CollisionWorld) void {
    const stats = &world.body_kinds.definitions[body.kind].stats;
    const ahead = body.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
    world.markSnow(trail, &.{
        .foot = stats.lowestPoint(.{ .position = body.position, .rotation = body.rotation }),
        .velocity = body.velocity,
        .width = if (stats.snow_print_width_metres > 0) stats.snow_print_width_metres else 2 * stats.radius_metres,
        .length = stats.snow_print_length_metres,
        .height = if (stats.snow_print_length_metres == 0) 2 * stats.radius_metres else 0,
        .heading = std.math.atan2(ahead.x, ahead.z),
        .mass_kilograms = stats.mass_kilograms,
    }, collision);
}

/// Has `thing` leave its outline in the snow where it lands and rests, and a track where it slides, by its
/// size, weight, and speed. Call it every tick for whatever moves, each with a `trail` of its own; bodies do so on their own.
pub fn markSnow(world: *World, trail: *SnowTrail, thing: *const SnowTrail.Thing, collision: *const CollisionWorld) void {
    const depth = world.snow.cover.deepest();
    if (depth == 0 or (trail.rested and thing.velocity.lengthSq() == 0)) return;
    const down: Vec3 = .{ .x = 0, .y = -depth - 2 * ground_margin, .z = 0 };
    const under = collision.castRay(thing.foot.add(.{ .x = 0, .y = ground_margin, .z = 0 }), down);
    const mark = trail.step(thing, if (under) |hit| hit.point.y else thing.foot.y - depth, depth) orelse return;
    const place = world.pressOrGrow(mark.print, if (mark.part == .goes_on) trail.piece else null) catch |err| none: {
        core.log.warn(.sim, "something leaves no print in the snow: {t}", .{err});
        break :none null;
    };
    trail.piece = if (mark.part == .whole) null else place;
}

/// Height, m, of what is under `feet`, from `over` m over them on down, or theirs where that is farther than a step.
fn groundUnder(world: *const World, feet: Vec3, over: f32, collision: *const CollisionWorld) f32 {
    const reach = world.movement.step_height_max + ground_margin;
    const hit = collision.castRay(feet.add(.{ .x = 0, .y = over, .z = 0 }), .{ .x = 0, .y = -over - reach, .z = 0 }) orelse return feet.y;
    return hit.point.y;
}

/// Sets off the mover `player` looks at within reach, or else the one underfoot.
fn use(world: *World, id: PlayerId, player: Player, collision: *const CollisionWorld) void {
    const movers = if (world.movers) |*movers| movers else return;
    const state = world.ecs.get(player.entity, .player_state).?; // `addPlayer` always adds it
    const eye = world.aimOrigin(id);
    const reach = player.input.viewDirection().scale(world.movement.mover_use_distance_max);
    if (use_target.target(collision, movers, eye, reach, state.ground_mover)) |index| _ = movers.activateBy(index, world.tick_count, eye);
}

/// Sets off the movers that open on touch and that `player` is moving, or trying to move, into.
fn touchMovers(world: *World, player: Player, collision: *const CollisionWorld) void {
    const movers = if (world.movers) |*movers| movers else return;
    const state = world.ecs.get(player.entity, .player_state).?; // `addPlayer` always adds it
    if (state.dead) return;
    const wish = PlayerMover.wishVelocity(player.input, &world.movement, 1);
    const path = state.velocity.scale(world.tickSeconds()).add(wish.dir.scale(touch_distance));
    if (path.lengthSq() == 0) return;
    const box = crouch.box(&world.movement, state.crouch_amount);
    var nearby: [touched_max]BodyId = undefined;
    for (collision.bodiesNear(box, state.position, path.length(), &nearby)) |id| {
        if (!movers.opensOnTouch(id.index())) continue;
        if (collision.castBoxAtBody(id, box, state.position, path) == null) continue;
        _ = movers.activateBy(id.index(), world.tick_count, state.position);
    }
}

/// Stops each mover that would crush a player this tick, before anyone moves.
fn blockMovers(world: *World, mover: PlayerMover) void {
    const movers = &world.movers.?;
    if (!movers.anyRunning()) return;
    for (world.players, 0..) |slot, id| {
        const player = slot orelse continue;
        const state = world.ecs.get(player.entity, .player_state).?.*; // `addPlayer` always adds it
        const box = crouch.box(&world.movement, state.crouch_amount);
        const body = riding.ride(mover.collision, movers, box, state, world.tick_count, world.movement.mover_carry_multiplier).crushed_by orelse continue;
        movers.block(body.index(), world.tick_count);
        mover.placeFor(world.tick_count);
        world.recordExtra(.{ .mover_blocked = .{ .mover = body.index(), .player = @intCast(id) } });
    }
}

/// Records the areas `player`, whose box is `half_extents` round `middle` or
/// who is nowhere when that is null, came into and left.
fn noticeIn(world: *World, player: PlayerId, middle: ?Vec3, half_extents: Vec3) void {
    for (0..world.areas.areas.len) |i| {
        const area = world.areas.entityOf(i);
        switch (world.areas.update(i, player, middle, half_extents) orelse continue) {
            .entered => world.recordExtra(.{ .area_entered = .{ .area = area, .player = player } }),
            .left => world.recordExtra(.{ .area_left = .{ .area = area, .player = player } }),
        }
    }
}

/// Copies changed mover states to their replicated components.
fn syncMovers(world: *World) void {
    const movers = if (world.movers) |*movers| movers else return;
    for (world.mover_entities, movers.states) |entity, state| {
        world.ecs.get(entity, .mover).?.* = state; // `init` adds it
    }
}

fn repeated(previous: InputCommand) InputCommand {
    var cmd = previous;
    cmd.presses = .{};
    return cmd;
}

const testing = std.testing;
const geometry = @import("movement/test_geometry.zig");

test "the world advances one tick per call and applies each player's command" {
    var world = try World.init(testing.allocator, .{ .max_players = 2 });
    defer world.deinit();
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const a = try world.addPlayer();
    const b = try world.addPlayer();
    var inputs: [2]?InputCommand = @splat(null);
    for (0..1000) |i| {
        inputs[a] = .{ .tick = @intCast(i), .forward = @intCast(i % 128) };
        inputs[b] = if (i % 2 == 0) .{ .tick = @intCast(i), .yaw = @intCast(i) } else null;
        world.tick(&inputs, &collision);
    }
    try testing.expectEqual(1000, world.tick_count);
    try testing.expectEqual(999 % 128, world.players[a].?.input.forward);
    try testing.expectEqual(998, world.players[b].?.input.yaw);
    try testing.expectEqual(999, world.players[b].?.input.tick);
}

test "an area notices each living player who comes in, goes, dies, or leaves the game" {
    const entities = [_]core.map_format.Entity{
        .{ .class = .{ .offset = 0, .len = 4 }, .position = .zero },
        .{ .class = .{ .offset = 0, .len = 4 }, .position = .{ .x = 10, .y = 1, .z = 0 }, .properties = .{ .offset = 4, .len = 16 } },
    };
    var world = try World.init(testing.allocator, .{ .max_players = 2, .map_entities = .{ .items = &entities, .strings = "here{\"size\":[4,2,1]}" } });
    defer world.deinit();
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const id = try world.addPlayer();
    _ = try world.addPlayer();
    const inputs: [2]?InputCommand = @splat(null);
    const half_width = world.movement.player_width / 2;
    // Below its floor by more than a head, beside it, and just in at each side.
    const cases = [_]struct { at: Vec3, inside: bool }{
        .{ .at = .{ .x = 10, .y = -1, .z = 0 }, .inside = false },
        .{ .at = .{ .x = 10, .y = 1.5, .z = 0 }, .inside = true },
        .{ .at = .{ .x = 10, .y = 2.2, .z = 0 }, .inside = false },
        .{ .at = .{ .x = 12 + half_width - 0.01, .y = 1.5, .z = 0 }, .inside = true },
        .{ .at = .{ .x = 10, .y = 1.5, .z = 1 + half_width + 0.01 }, .inside = false },
        .{ .at = .{ .x = 10, .y = 1.5, .z = -1 - half_width + 0.01 }, .inside = true },
    };
    var was_inside = false;
    for (cases) |case| {
        world.playerState(id).?.* = .{ .position = case.at };
        world.clearEvents();
        world.tick(&inputs, &collision);
        try testing.expectEqual(@intFromBool(case.inside != was_inside), world.events.items.len);
        if (case.inside != was_inside) switch (world.events.items[0].event) {
            .area_entered => |entered| try testing.expect(case.inside and entered.area == 1 and entered.player == id),
            .area_left => |left| try testing.expect(!case.inside and left.area == 1 and left.player == id),
            else => return error.TestUnexpectedEvent,
        };
        was_inside = case.inside;
    }
    world.clearEvents();
    world.playerState(id).?.dead = true;
    world.tick(&inputs, &collision);
    try testing.expectEqual(.area_left, std.meta.activeTag(world.events.items[0].event));
    world.playerState(id).?.* = .{ .position = cases[1].at };
    world.tick(&inputs, &collision);
    world.clearEvents();
    world.removePlayer(id);
    try testing.expectEqual(.area_left, std.meta.activeTag(world.events.items[0].event));
    try testing.expectEqual(.player_left, std.meta.activeTag(world.events.items[1].event));
}

test "a missing command repeats held input but not presses" {
    var world = try World.init(testing.allocator, .{ .tick_rate_hz = 64, .max_players = 1 });
    defer world.deinit();
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const id = try world.addPlayer();
    var inputs: [1]?InputCommand = .{.{ .forward = 127, .buttons = .{ .jump = true }, .presses = .{ .jump = 2 } }};
    world.tick(&inputs, &collision);
    inputs[id] = null;
    world.tick(&inputs, &collision);
    const input = world.players[id].?.input;
    try testing.expectEqual(127, input.forward);
    try testing.expect(input.buttons.jump);
    try testing.expectEqual(0, input.presses.jump);
}

test "player slots fill lowest first, reuse freed slots, and own their entity" {
    const slots = 10;
    var world = try World.init(testing.allocator, .{ .max_players = slots });
    defer world.deinit();
    for (0..slots) |i| try testing.expectEqual(i, try world.addPlayer());
    try testing.expectError(error.WorldFull, world.addPlayer());
    const entity = world.players[5].?.entity;
    try testing.expectEqual(5, world.ecs.get(entity, .player).?.*);
    world.removePlayer(5);
    world.removePlayer(5);
    try testing.expect(!world.ecs.isAlive(entity));
    try testing.expectEqual(5, try world.addPlayer());
    try testing.expectEqual(slots, world.ecs.count());
}

test "each tick moves players by their command and the configured movement" {
    var params: MovementParams = .{};
    params.ground_speed = 4;
    var world = try World.init(testing.allocator, .{ .max_players = 2, .movement = params });
    defer world.deinit();
    var collision = try geometry.floorAndWall(testing.allocator);
    defer collision.deinit();
    const runner = try world.addPlayer();
    const idle = try world.addPlayer();
    const runner_state = world.ecs.get(world.players[runner].?.entity, .player_state).?;
    runner_state.* = .{ .position = geometry.v(0, 0, -40), .on_ground = true };
    world.ecs.get(world.players[idle].?.entity, .player_state).?.* = .{ .on_ground = true };

    var inputs: [2]?InputCommand = .{ .{ .forward = 127 }, .{} };
    world.tick(&inputs, &collision);
    inputs = @splat(null);
    for (0..255) |_| world.tick(&inputs, &collision);

    try testing.expectApproxEqAbs(4, runner_state.velocity.z, 1e-3);
    const idle_state = world.ecs.get(world.players[idle].?.entity, .player_state).?;
    try testing.expectEqual(0, idle_state.position.z);
    try testing.expect(idle_state.on_ground);
}

test "joins and leaves are recorded with their tick until cleared, and leaving never needs memory" {
    var world = try World.init(testing.allocator, .{ .max_players = 3 });
    defer world.deinit();
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const a = try world.addPlayer();
    const entity = world.players[a].?.entity;
    var inputs: [3]?InputCommand = @splat(null);
    world.tick(&inputs, &collision);
    const b = try world.addPlayer();
    _ = try world.addPlayer();
    world.clearEvents();
    world.removePlayer(a);
    world.removePlayer(b);
    world.removePlayer(b);
    try testing.expectEqual(2, world.events.items.len);
    try testing.expectEqual(EventRecord{ .tick = 1, .event = .{ .player_left = .{ .player = a } } }, world.events.items[0]);
    try testing.expectEqual(b, world.events.items[1].event.player_left.player);

    world.clearEvents();
    const again = try world.addPlayer();
    try testing.expectEqual(a, again);
    try testing.expectEqual(EventRecord{ .tick = 1, .event = .{ .player_joined = .{ .player = a, .entity = world.players[a].?.entity } } }, world.events.items[0]);
    try testing.expect(!world.players[a].?.entity.eql(entity));
}

fn spawnAt(x: f32) Map.Spawn {
    return .{ .position = .{ .x = x, .y = 0, .z = 0 }, .yaw = 0 };
}

test "players take the spawns in turn, wrapping round" {
    const spawns = [_]Map.Spawn{ spawnAt(0), spawnAt(5), spawnAt(10) };
    var world = try World.init(testing.allocator, .{ .max_players = 4, .spawns = &spawns });
    defer world.deinit();
    for ([_]f32{ 0, 5, 10 }) |x| {
        const id = try world.addPlayer();
        try testing.expectEqual(x, world.playerState(id).?.position.x);
        world.playerState(id).?.position.x = 100;
    }
    const wrapped = try world.addPlayer();
    try testing.expectEqual(0, world.playerState(wrapped).?.position.x);
}

test "a spawn a living player stands on is skipped, and a dead player's is not" {
    const spawns = [_]Map.Spawn{ spawnAt(0), spawnAt(5), spawnAt(10) };
    var world = try World.init(testing.allocator, .{ .max_players = 3, .spawns = &spawns });
    defer world.deinit();
    const standing = try world.addPlayer();
    const moved = try world.addPlayer();
    world.playerState(moved).?.position.x = 100;
    const third = try world.addPlayer();
    world.playerState(third).?.position.x = 100;

    world.kill(third, -1);
    world.respawn(third);
    try testing.expectEqual(5, world.playerState(third).?.position.x);
    world.playerState(third).?.position.x = 100;

    world.next_spawn = 0;
    world.kill(standing, -1);
    world.kill(third, -1);
    world.respawn(third);
    try testing.expectEqual(0, world.playerState(third).?.position.x);
}

test "when every spawn is taken the next one is used anyway" {
    const spawns = [_]Map.Spawn{ spawnAt(0), spawnAt(5) };
    var world = try World.init(testing.allocator, .{ .max_players = 4, .spawns = &spawns });
    defer world.deinit();
    _ = try world.addPlayer();
    _ = try world.addPlayer();
    const third = try world.addPlayer();
    const fourth = try world.addPlayer();
    try testing.expectEqual(0, world.playerState(third).?.position.x);
    try testing.expectEqual(5, world.playerState(fourth).?.position.x);
}

test "as many shots may shake snow loose as where the most can lie, also of one weapon fired on and on" {
    var world: World = try .init(testing.allocator, .{});
    defer world.deinit();
    world.snow.cover.depths = @splat(0.3);
    const chance = (Snow.Params{}).slide_shot_chance;
    var shook: u32 = 0;
    var lucky: u32 = 0;
    for (0..10000) |i| if (world.shakingRoll(@as(u64, 3) << 40 | (i * 12) << 8 | i % 256)) |roll| {
        shook += 1;
        lucky += @intFromBool(roll < chance);
    };
    try testing.expect(shook > lucky);
    const expected = 10000 * chance;
    try testing.expectApproxEqAbs(expected, @as(f32, @floatFromInt(lucky)), 0.2 * expected);
}

test "a broken mover comes back once no player stands in its place" {
    var data: CollisionWorld = .init(testing.allocator);
    defer data.deinit();
    const corners = [_]core.math.Vec3{ .{ .x = -1, .y = 0.5, .z = -1 }, .{ .x = 1, .y = 0.5, .z = -1 }, .{ .x = 0, .y = 0.5, .z = 1 } };
    const triangles = [_][3]u32{.{ 0, 2, 1 }};
    _ = try data.addBody(&corners, &triangles, .{});
    const definitions = [_]core.map_format.Mover{.{ .kind = .breakable }};
    var world: World = try .init(testing.allocator, .{ .movers = .{ .collision = &data, .definitions = &definitions } });
    defer world.deinit();
    const id = try world.addPlayer();
    world.playerState(id).?.position = .zero;

    world.movers.?.breakMover(0);
    world.movers.?.place(0);
    try testing.expect(!world.restoreMover(0));
    try testing.expect(world.movers.?.states[0].broken);
    world.playerState(id).?.position = .{ .x = 5, .y = 0, .z = 0 };
    try testing.expect(world.restoreMover(0));
    try testing.expect(!world.movers.?.states[0].broken);
    try testing.expect(data.castRay(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = -1, .z = 0 }) != null);
}

test "a hand reaches over a crate past walls for players only, but not through a wall or into the crate" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const Block = struct {
        fn add(into: *CollisionWorld, low: Vec3, high: Vec3, players_only: bool) !void {
            var corners: [8]Vec3 = undefined;
            for (&corners, 0..) |*corner, i| corner.* = .{
                .x = if (i & 1 == 0) low.x else high.x,
                .y = if (i & 2 == 0) low.y else high.y,
                .z = if (i & 4 == 0) low.z else high.z,
            };
            const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 5, 7, 6 }, .{ 0, 1, 4 }, .{ 1, 5, 4 }, .{ 2, 6, 3 }, .{ 3, 6, 7 }, .{ 0, 4, 2 }, .{ 2, 4, 6 }, .{ 1, 3, 5 }, .{ 3, 7, 5 } };
            if (players_only) try into.addBoxesOnlyMesh(&corners, &triangles) else try into.addMesh(&corners, &triangles);
        }
    };
    // A crate with a wall for players round it, and beside it a real wall.
    try Block.add(&collision, .{ .x = -0.5, .y = 0, .z = 0.5 }, .{ .x = 0.5, .y = 1, .z = 1.5 }, false);
    try Block.add(&collision, .{ .x = -0.6, .y = 0, .z = 0.4 }, .{ .x = 0.6, .y = 3, .z = 1.6 }, true);
    try Block.add(&collision, .{ .x = 3, .y = 0, .z = 0.5 }, .{ .x = 9, .y = 3, .z = 0.6 }, false);
    const eye: Vec3 = .{ .x = 0, .y = 1.3, .z = 0 };

    const on_top: Vec3 = .{ .x = 0, .y = 1.06, .z = 0.9 };
    try testing.expect(handPosition(&collision, eye, on_top.sub(eye)).sub(on_top).length() < 1e-3);
    // Its look is blocked by the crate's edge, but an arm gets over it.
    const behind: Vec3 = .{ .x = 0, .y = 0.7, .z = 1.6 };
    try testing.expect(handPosition(&collision, eye, behind.sub(eye)).sub(behind).length() < 1e-3);
    const inside = handPosition(&collision, eye, .{ .x = 0, .y = -0.4, .z = 0.9 });
    try testing.expectApproxEqAbs(1 + hand_radius, inside.y, 0.01);
    try testing.expectApproxEqAbs(0.9, inside.z, 0.01);

    const before_wall: Vec3 = .{ .x = 6, .y = 1.3, .z = 0 };
    const held_back = handPosition(&collision, before_wall, .{ .x = 0.1, .y = -0.1, .z = 0.9 });
    try testing.expectApproxEqAbs(0.5 - hand_radius, held_back.z, 0.01);
    // A muzzle gets right up to it, and no farther from the eye than arms are long.
    try testing.expectApproxEqAbs(0.5 - wall_margin, muzzlePosition(&collision, before_wall, .{ .x = 0.1, .y = -0.1, .z = 0.9 }).z, 0.01);
    try testing.expectApproxEqAbs(muzzle_reach_max, muzzlePosition(&collision, eye, .{ .x = 0, .y = 1.9, .z = -1.9 }).sub(eye).length(), 1e-3);
}
