//! The host API: every function a module's scripts may call, described once.
//! A runtime binds each entry of `functions` its host's side has into its
//! language by name, converting arguments to `Value`s by `Param.type` and
//! passing them to `call`, so no language's bindings can drift from this
//! table. `doc/HOST_API.md` documents it for module authors.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const log = core.log;
const Vec3 = core.math.Vec3;
const Host = @import("Host.zig");
const Presentation = @import("Presentation.zig");
const ScriptRuntime = @import("ScriptRuntime.zig");

/// Where a module's scripts run: beside the world on the server, or beside
/// the screen and speakers on each client.
pub const Side = enum { server, client };

/// The sides a function or event exists on.
pub const Sides = enum {
    server,
    client,
    both,

    /// Whether `side` is one of them.
    pub fn has(sides: Sides, side: Side) bool {
        return switch (sides) {
            .both => true,
            .server => side == .server,
            .client => side == .client,
        };
    }
};

/// A script function the runtime keeps alive for the host; issued by the
/// runtime that owns the script, meaningless to any other runtime. A host
/// function keeps a callback argument only when it succeeds; after an error
/// the runtime frees it.
pub const Callback = enum(u32) { _ };

/// The kinds of values crossing between scripts and the host.
pub const ValueType = enum {
    boolean,
    integer,
    number,
    string,
    /// An opaque entity handle; stale once the entity is destroyed.
    entity,
    vec3,
    /// A script function; parameters only.
    callback,
    /// A boolean, integer, number, or string, whichever the value is;
    /// results and `Function.rest` only.
    any,
};

/// A value crossing between scripts and the host. Strings passed into the
/// host live only for the call; strings it returns stay valid until the
/// value they came from changes.
pub const Value = union(enum) {
    boolean: bool,
    integer: i64,
    number: f64,
    string: []const u8,
    entity: sim.Entity,
    vec3: Vec3,
    callback: Callback,

    /// Whether this value is of type `expected`.
    pub fn is(value: Value, expected: ValueType) bool {
        return switch (expected) {
            .any => value == .boolean or value == .integer or value == .number or value == .string,
            inline else => |tag| value == @field(std.meta.Tag(Value), @tagName(tag)),
        };
    }
};

/// Events a script can subscribe to with `event_subscribe`, by name. All
/// but `tick` and `frame` happen on the server only.
pub const Event = enum {
    /// Once per tick of the script's side, after the timers due that tick;
    /// no arguments.
    tick,
    /// Client only: once per frame drawn, which is when HUD functions may
    /// draw; argument: seconds since the last frame (`number`).
    frame,
    /// A player took a slot and stands at the spawn point; arguments: the
    /// slot (`integer`) and the player's `entity`.
    player_joined,
    /// A player left and their entity is destroyed; argument: the slot (`integer`).
    player_left,
    /// A player stopped a mover moving; arguments: the mover (`integer`) and
    /// the player's slot (`integer`).
    mover_blocked,
    /// A door or elevator got to an end; arguments: the mover (`integer`) and
    /// whether it is the far one (`boolean`).
    mover_arrived,
    /// A mover was broken; argument: the mover (`integer`).
    mover_broken,
    /// A living player came into the box of an entity of the map; arguments:
    /// the entity (`integer`, as for `map_entity_class`) and the player's slot (`integer`).
    area_entered,
    /// That player went out of it, died, or left the game; the same arguments.
    area_left,
    /// A player's weapon went off; argument: the slot (`integer`).
    player_fired,
    /// A hand in a headset made what it holds ready to go off, as by pulling its pin; argument: the slot (`integer`).
    player_primed,
    /// A hand in a headset closes to take up something that is not on its player, which
    /// `player_hand_body` finds, raised every tick until it has it; argument: the slot (`integer`).
    player_grabbed,
    /// A hand in a headset or the button for it let go of a weapon, which the player no longer has;
    /// arguments: the slot (`integer`), the weapon's name (`string`), and the
    /// rounds in its magazine and beside it (`integer`).
    weapon_dropped,
    /// A shot hit a player; arguments: the attacker's and the victim's slots
    /// (`integer`), the damage (`integer`), and whether it hit the head (`boolean`).
    player_shot,
    /// A shot hit a mover; arguments: the mover, the shooter's slot, and the
    /// damage (`integer`).
    mover_shot,
    /// A player died; arguments: the slot and the killer's slot, -1 for none (`integer`).
    player_died,
    /// A dead player came back at a spawn point; argument: the slot (`integer`).
    player_spawned,

    /// The sides the event happens on.
    pub fn sides(event: Event) Sides {
        return switch (event) {
            .tick => .both,
            .frame => .client,
            else => .server,
        };
    }
};

/// Splits a module's id from the name in a module event, `<id>.<name>`.
/// Engine events have none, so their names stay checked against `Event`.
const module_event_separator = '.';

/// Every way a host function can refuse a call; a runtime raises it as a
/// script error with `errorMessage`.
pub const Error = error{
    OutOfMemory,
    /// The argument count or a type does not match the function's `params`.
    WrongArguments,
    StaleEntity,
    /// Players' entities are removed by the engine when the player leaves.
    PlayerEntity,
    UnknownCvar,
    UnknownEvent,
    /// A module may raise only `<its id>.<name>`.
    ForeignEvent,
    /// `Host.event_depth_max` raises are already running inside each other.
    EventsTooDeep,
    UnknownMover,
    UnknownMapEntity,
    UnknownPlayer,
    UnknownWeapon,
    UnknownBody,
    /// The server's world was made without physics bodies.
    NoBodies,
    /// `body_spawn_thrown` for a hand that holds on.
    NothingLetGo,
    /// A position or velocity with a part that is not a finite number.
    NotFinite,
    /// The player is already dead, or already alive.
    WrongLifeState,
    InvalidTimerDelay,
    /// The function does not exist on the side the script runs on.
    WrongSide,
    /// The event never happens on the side the script runs on.
    EventOnOtherSide,
    /// A HUD function was called outside a `frame` handler.
    NotInFrame,
    UnknownAnchor,
    /// A sky value that is negative, not a finite number, or past its
    /// limit, a bad image name, or a second atmosphere.
    InvalidSky,
    /// A hollow in the snow with a value that is not finite or past its limit.
    InvalidPrint,
    /// A weather value that is not finite or past its limit, or a name that is no file name.
    InvalidWeather,
    /// An effect with no path or one too long, or a place that is not finite.
    InvalidEffect,
    /// The sky already holds `sim.Sky.layers_max` layers.
    SkyFull,
    /// The sky has no layer of the kind the function changes there.
    UnknownSkyLayer,
};

/// A readable description of `err` for the script error a runtime raises.
pub fn errorMessage(err: Error) []const u8 {
    return switch (err) {
        error.OutOfMemory => "out of memory",
        error.WrongArguments => "wrong number or types of arguments",
        error.StaleEntity => "the entity was destroyed",
        error.PlayerEntity => "a player's entity cannot be destroyed",
        error.UnknownCvar => "no cvar has that name",
        error.UnknownEvent => "no event has that name",
        error.ForeignEvent => "a module can only raise events named after its own id, as <id>.<name>",
        error.EventsTooDeep => "events are raised too deep inside each other",
        error.UnknownMover => "the map has no such mover",
        error.UnknownMapEntity => "the map has no such entity",
        error.UnknownPlayer => "no player is in that slot",
        error.UnknownWeapon => "the server has no such weapon",
        error.UnknownBody => "the server has no such kind of body",
        error.NoBodies => "this server has no physics bodies",
        error.NothingLetGo => "the player's hand lets go of nothing",
        error.NotFinite => "a position or velocity must be made of finite numbers",
        error.WrongLifeState => "the player is already in that state",
        error.InvalidTimerDelay => "the timer delay must be a number of seconds from 0 to a day",
        error.WrongSide => "that function does not exist on this side (server or client)",
        error.EventOnOtherSide => "that event only happens on the other side (server or client)",
        error.NotInFrame => "HUD functions only work inside a frame handler",
        error.UnknownAnchor => "an anchor is left, center, or right, then _top, _center, or _bottom",
        error.InvalidPrint => "a hollow in the snow is over 0 and at most 16 m wide and long, and its depth and rim are from 0 to 1",
        error.InvalidWeather => "a weather value must be a finite number inside its limits, and a name only letters, digits, _, and -",
        error.InvalidSky => "a sky value must be a finite number from 0 to its limit, the sun direction not zero, an image name a file name, and the sky may hold one atmosphere",
        error.InvalidEffect => "an effect needs a path of at most 55 bytes and a place made of finite numbers",
        error.SkyFull => "a sky holds at most 8 layers",
        error.UnknownSkyLayer => "the sky has no layer of that kind there",
    };
}

/// The module whose script is calling, and the runtime running it.
pub const Caller = struct {
    /// Owned by the module's `Manifest`.
    module_id: []const u8,
    runtime: ScriptRuntime,
};

/// One function argument.
pub const Param = struct {
    name: []const u8,
    type: ValueType,
};

/// One host function, as a runtime binds it.
pub const Function = struct {
    /// The script-visible name, snake_case, broad to narrow.
    name: []const u8,
    /// One line for module authors and generated bindings.
    doc: []const u8,
    /// The sides whose scripts get the function.
    sides: Sides,
    params: []const Param,
    /// The type of up to `rest_args_max` further arguments after `params`,
    /// or null for a function that takes none.
    rest: ?ValueType = null,
    /// Null for a function that returns nothing. Any function may also
    /// return null (nil) where its `doc` says so.
    result: ?ValueType,
    /// Runs the call; `args` already match `params`.
    impl: *const fn (host: *Host, caller: Caller, args: []const Value) Error!?Value,
};

/// The most arguments `Function.rest` can take.
pub const rest_args_max = 8;

/// The longest timer delay `timer_start` accepts, seconds.
pub const timer_delay_seconds_max: f64 = 24 * 60 * 60;

/// The canonical host API.
pub const functions = [_]Function{
    .{
        .name = "log_info",
        .doc = "Logs a message, tagged with the module id.",
        .sides = .both,
        .params = &.{.{ .name = "message", .type = .string }},
        .result = null,
        .impl = logInfo,
    },
    .{
        .name = "log_warn",
        .doc = "Logs a warning, tagged with the module id.",
        .sides = .both,
        .params = &.{.{ .name = "message", .type = .string }},
        .result = null,
        .impl = logWarn,
    },
    .{
        .name = "cvar_get",
        .doc = "The current value of the named cvar.",
        .sides = .both,
        .params = &.{.{ .name = "name", .type = .string }},
        .result = .any,
        .impl = cvarGet,
    },
    .{
        .name = "mover_find",
        .doc = "The mover with this object name in the map; nil if there is none.",
        .sides = .server,
        .params = &.{.{ .name = "name", .type = .string }},
        .result = .integer,
        .impl = moverFind,
    },
    .{
        .name = "mover_count",
        .doc = "How many movers the map has; they are numbered from 0.",
        .sides = .server,
        .params = &.{},
        .result = .integer,
        .impl = moverCount,
    },
    .{
        .name = "map_entity_count",
        .doc = "How many entities the map has; they are numbered from 0.",
        .sides = .server,
        .params = &.{},
        .result = .integer,
        .impl = mapEntityCount,
    },
    .{
        .name = "map_entity_class",
        .doc = "The class of an entity of the map.",
        .sides = .server,
        .params = &.{.{ .name = "map_entity", .type = .integer }},
        .result = .string,
        .impl = mapEntityClass,
    },
    .{
        .name = "map_entity_property",
        .doc = "The map entity's custom property of this name; nil if it has none, or one that is not a boolean, number, or string.",
        .sides = .server,
        .params = &.{ .{ .name = "map_entity", .type = .integer }, .{ .name = "name", .type = .string } },
        .result = .any,
        .impl = mapEntityProperty,
    },
    .{
        .name = "map_entity_property_name",
        .doc = "The name of the map entity's custom property number `index`, from 0; nil past the last one.",
        .sides = .server,
        .params = &.{ .{ .name = "map_entity", .type = .integer }, .{ .name = "index", .type = .integer } },
        .result = .string,
        .impl = mapEntityPropertyName,
    },
    .{
        .name = "mover_activate",
        .doc = "Sets a door or elevator going, as a player's use does; returns whether it started.",
        .sides = .server,
        .params = &.{.{ .name = "mover", .type = .integer }},
        .result = .boolean,
        .impl = moverActivate,
    },
    .{
        .name = "mover_property",
        .doc = "The mover's custom property of this name in the map; nil if it has none, or one that is not a boolean, number, or string.",
        .sides = .server,
        .params = &.{ .{ .name = "mover", .type = .integer }, .{ .name = "name", .type = .string } },
        .result = .any,
        .impl = moverProperty,
    },
    .{
        .name = "player_health",
        .doc = "The player's health.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .integer,
        .impl = playerHealth,
    },
    .{
        .name = "player_set_health",
        .doc = "Sets the player's health, shown on their HUD; death is the separate player_kill.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "health", .type = .integer } },
        .result = null,
        .impl = playerSetHealth,
    },
    .{
        .name = "player_alive",
        .doc = "Whether the player is alive.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .boolean,
        .impl = playerAlive,
    },
    .{
        .name = "player_kill",
        .doc = "Kills a living player and raises player_died; killer is a slot, or -1 for none.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "killer", .type = .integer } },
        .result = null,
        .impl = playerKill,
    },
    .{
        .name = "player_respawn",
        .doc = "Brings a dead player back at the spawn point with full health and raises player_spawned.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = null,
        .impl = playerRespawn,
    },
    .{
        .name = "player_give_weapon",
        .doc = "Puts a full weapon from the server's weapons.zon into the player's slot for it, replacing what was there.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "weapon", .type = .string } },
        .result = null,
        .impl = playerGiveWeapon,
    },
    .{
        .name = "player_weapon",
        .doc = "The name of the weapon the player has in hand; nil with empty hands.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .string,
        .impl = playerWeapon,
    },
    .{
        .name = "player_eye_position",
        .doc = "Where the player's eye is, in metres.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .vec3,
        .impl = playerEyePosition,
    },
    .{
        .name = "player_view_direction",
        .doc = "The unit direction the player looked along in their latest command, without weapon kick.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .vec3,
        .impl = playerViewDirection,
    },
    .{
        .name = "player_hand_position",
        .doc = "Where the player's hand is, in metres, never behind a wall; nil when it does nothing the server knows of, as without a headset.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .vec3,
        .impl = playerHandPosition,
    },
    .{
        .name = "player_hand_primed",
        .doc = "Whether what the player's hand holds or lets go of was made ready to go off, as by pulling its pin; nil as for player_hand_position.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .boolean,
        .impl = playerHandPrimed,
    },
    .{
        .name = "player_has_hands",
        .doc = "Whether the player has hands of their own in the game, as with a headset on.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .boolean,
        .impl = playerHasHands,
    },
    .{
        .name = "player_throw_strength",
        .doc = "How hard the player throws by a button, from 0 for the lightest to 1; nil for one who has hands of their own in the game.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .number,
        .impl = playerThrowStrength,
    },
    .{
        .name = "player_hand_body",
        .doc = "The physics body the player's hand closes round, the nearest within its reach; nil when there is none.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = .entity,
        .impl = playerHandBody,
    },
    .{
        .name = "player_take_weapon",
        .doc = "Puts a weapon from the server's weapons.zon into the player's hand, as one it took up, with this many rounds in its magazine and beside it, in place of what was in its slot; `primed` says whether it is about to go off.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "weapon", .type = .string }, .{ .name = "magazine", .type = .integer }, .{ .name = "reserve", .type = .integer }, .{ .name = "primed", .type = .boolean } },
        .result = null,
        .impl = playerTakeWeapon,
    },
    .{
        .name = "player_weapon_magazine",
        .doc = "How many rounds are in the magazine of the weapon the player carries; nil when they do not have it.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "weapon", .type = .string } },
        .result = .integer,
        .impl = playerWeaponMagazine,
    },
    .{
        .name = "player_weapon_reserve",
        .doc = "How many rounds the player carries beside the magazine of the weapon; nil when they do not have it.",
        .sides = .server,
        .params = &.{ .{ .name = "player", .type = .integer }, .{ .name = "weapon", .type = .string } },
        .result = .integer,
        .impl = playerWeaponReserve,
    },
    .{
        .name = "player_set_off_weapon",
        .doc = "Has what the player holds go off now without them, using up a round; player_fired is not raised.",
        .sides = .server,
        .params = &.{.{ .name = "player", .type = .integer }},
        .result = null,
        .impl = playerSetOffWeapon,
    },
    .{
        .name = "mover_break",
        .doc = "Takes a mover out of the world until `mover_restore`.",
        .sides = .server,
        .params = &.{.{ .name = "mover", .type = .integer }},
        .result = null,
        .impl = moverBreak,
    },
    .{
        .name = "mover_restore",
        .doc = "Brings a broken mover back; returns false, leaving it broken, while a player is in its place.",
        .sides = .server,
        .params = &.{.{ .name = "mover", .type = .integer }},
        .result = .boolean,
        .impl = moverRestore,
    },
    .{
        .name = "entity_create",
        .doc = "A new entity with no components.",
        .sides = .server,
        .params = &.{},
        .result = .entity,
        .impl = entityCreate,
    },
    .{
        .name = "entity_destroy",
        .doc = "Destroys an entity and its components; a destroyed one is left alone, a player's is refused.",
        .sides = .server,
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = null,
        .impl = entityDestroy,
    },
    .{
        .name = "entity_alive",
        .doc = "Whether the entity exists.",
        .sides = .server,
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .boolean,
        .impl = entityAlive,
    },
    .{
        .name = "entity_position",
        .doc = "Where the entity is, in metres: a player's feet, a body's centre; nil if it has no position or was destroyed.",
        .sides = .server,
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .vec3,
        .impl = entityPosition,
    },
    .{
        .name = "entity_set_position",
        .doc = "Moves the entity to a point at once, in metres, giving it a position if it has none.",
        .sides = .server,
        .params = &.{ .{ .name = "entity", .type = .entity }, .{ .name = "position", .type = .vec3 } },
        .result = null,
        .impl = entitySetPosition,
    },
    .{
        .name = "entity_velocity",
        .doc = "The entity's velocity, in m/s; nil if it has no position or was destroyed.",
        .sides = .server,
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .vec3,
        .impl = entityVelocity,
    },
    .{
        .name = "entity_set_velocity",
        .doc = "Sets the entity's velocity, in m/s, giving it a position if it has none.",
        .sides = .server,
        .params = &.{ .{ .name = "entity", .type = .entity }, .{ .name = "velocity", .type = .vec3 } },
        .result = null,
        .impl = entitySetVelocity,
    },
    .{
        .name = "body_spawn_thrown",
        .doc = "A new entity that is a physics body of a kind from the server's bodies.zon, sent off as the player lets go of it, with the player's own movement: a hand in a headset from where it is, turned and moving as it did, at most at sv_throw_speed_max; a button from before the player, at sv_drop_speed or up to sv_drop_speed_max. Only for a player who lets go of something.",
        .sides = .server,
        .params = &.{ .{ .name = "kind", .type = .string }, .{ .name = "player", .type = .integer } },
        .result = .entity,
        .impl = bodySpawnThrown,
    },
    .{
        .name = "body_spawn",
        .doc = "A new entity that is a physics body of a kind from the server's bodies.zon, centred on a point and moving at a velocity.",
        .sides = .server,
        .params = &.{ .{ .name = "kind", .type = .string }, .{ .name = "position", .type = .vec3 }, .{ .name = "velocity", .type = .vec3 } },
        .result = .entity,
        .impl = bodySpawn,
    },
    .{
        .name = "sky_set_sun",
        .doc = "Sets the sky's first sun: the direction toward it, its colour (x, y, z as linear r, g, b), and its strength in W/m^2.",
        .sides = .server,
        .params = &.{ .{ .name = "direction", .type = .vec3 }, .{ .name = "color", .type = .vec3 }, .{ .name = "strength", .type = .number } },
        .result = null,
        .impl = skySetSun,
    },
    .{
        .name = "sky_set_air",
        .doc = "Sets how the sky's atmosphere colours it (x, y, z multiply its red, green, blue scattering; 1 is Earth) and its haze (1 is a clear day).",
        .sides = .server,
        .params = &.{ .{ .name = "color", .type = .vec3 }, .{ .name = "haze", .type = .number } },
        .result = null,
        .impl = skySetAir,
    },
    .{
        .name = "sky_set_ground",
        .doc = "Sets the colour of the atmosphere's ground below the horizon (x, y, z as linear r, g, b, 0 to 1).",
        .sides = .server,
        .params = &.{.{ .name = "color", .type = .vec3 }},
        .result = null,
        .impl = skySetGround,
    },
    .{
        .name = "sky_clear",
        .doc = "Takes every layer out of the sky, so it is black until layers are added.",
        .sides = .server,
        .params = &.{},
        .result = null,
        .impl = skyClear,
    },
    .{
        .name = "sky_add_atmosphere",
        .doc = "Adds the atmosphere in front of the sky's layers: its air colour, haze, and ground colour as `sky_set_air` and `sky_set_ground`. Returns its layer.",
        .sides = .server,
        .params = &.{ .{ .name = "color", .type = .vec3 }, .{ .name = "haze", .type = .number }, .{ .name = "ground", .type = .vec3 } },
        .result = .integer,
        .impl = skyAddAtmosphere,
    },
    .{
        .name = "sky_add_image",
        .doc = "Adds an image from the skies folder in front of the sky's layers: its name without .hdr, its turn in degrees (x yaw, y pitch, z roll), its tint, and its opacity 0 to 1. Returns its layer.",
        .sides = .server,
        .params = &.{ .{ .name = "name", .type = .string }, .{ .name = "rotation", .type = .vec3 }, .{ .name = "tint", .type = .vec3 }, .{ .name = "opacity", .type = .number } },
        .result = .integer,
        .impl = skyAddImage,
    },
    .{
        .name = "sky_add_sun",
        .doc = "Adds a sun in front of the sky's layers, as `sky_set_sun`. Returns its layer.",
        .sides = .server,
        .params = &.{ .{ .name = "direction", .type = .vec3 }, .{ .name = "color", .type = .vec3 }, .{ .name = "strength", .type = .number } },
        .result = .integer,
        .impl = skyAddSun,
    },
    .{
        .name = "sky_set_image_mipmaps",
        .doc = "Whether the image layer is drawn from smaller copies where it shows small (on by default).",
        .sides = .server,
        .params = &.{ .{ .name = "layer", .type = .integer }, .{ .name = "on", .type = .boolean } },
        .result = null,
        .impl = skySetImageMipmaps,
    },
    .{
        .name = "sky_set_image_remove_sun",
        .doc = "Whether the image layer's own sun is taken out of it (off by default).",
        .sides = .server,
        .params = &.{ .{ .name = "layer", .type = .integer }, .{ .name = "on", .type = .boolean } },
        .result = null,
        .impl = skySetImageRemoveSun,
    },
    .{
        .name = "sky_set_sun_follow_image",
        .doc = "Whether the sun layer takes its direction, light, and size from the sun found in the nearest image layer behind it.",
        .sides = .server,
        .params = &.{ .{ .name = "layer", .type = .integer }, .{ .name = "on", .type = .boolean } },
        .result = null,
        .impl = skySetSunFollowImage,
    },
    .{
        .name = "sky_set_sun_size",
        .doc = "Sets the sun layer's disc, degrees across (the real sun's is about 0.53).",
        .sides = .server,
        .params = &.{ .{ .name = "layer", .type = .integer }, .{ .name = "degrees", .type = .number } },
        .result = null,
        .impl = skySetSunSize,
    },
    .{
        .name = "sky_set_sun_shadows",
        .doc = "Whether the sun layer lights and shadows the whole map live, the costly part of a sun; only on maps without a sun baked into them.",
        .sides = .server,
        .params = &.{ .{ .name = "layer", .type = .integer }, .{ .name = "on", .type = .boolean } },
        .result = null,
        .impl = skySetSunShadows,
    },
    .{
        .name = "weather_temperature",
        .doc = "The temperature of the air as the map and scripts have it, degrees Celsius; not that of a server operator's cvars while those are in charge.",
        .sides = .server,
        .params = &.{},
        .result = .number,
        .impl = weatherTemperature,
    },
    .{
        .name = "weather_set_temperature",
        .doc = "Sets the temperature of the air, degrees Celsius, -100 to 100: what falls lies as snow below 0 and melts above.",
        .sides = .server,
        .params = &.{.{ .name = "degrees", .type = .number }},
        .result = null,
        .impl = weatherSetTemperature,
    },
    .{
        .name = "weather_set_wind",
        .doc = "Sets the wind, m/s, by where it blows to.",
        .sides = .server,
        .params = &.{.{ .name = "velocity", .type = .vec3 }},
        .result = null,
        .impl = weatherSetWind,
    },
    .{
        .name = "weather_set_gustiness",
        .doc = "Sets how much the wind comes in gusts, from 0, always the same, to 1, from still to more than twice as hard.",
        .sides = .server,
        .params = &.{.{ .name = "gustiness", .type = .number }},
        .result = null,
        .impl = weatherSetGustiness,
    },
    .{
        .name = "weather_set_clouds",
        .doc = "Sets how much of the sky clouds cover, from 0 to 1, dimming the sun. Without it, or at -1, there are as many as what falls needs.",
        .sides = .server,
        .params = &.{.{ .name = "cover", .type = .number }},
        .result = null,
        .impl = weatherSetClouds,
    },
    .{
        .name = "weather_set_haze",
        .doc = "Sets how thick the haze in the open is, from 0 to 1, hiding what is far away. Without it, or at -1, there is as much as what falls needs.",
        .sides = .server,
        .params = &.{.{ .name = "thickness", .type = .number }},
        .result = null,
        .impl = weatherSetHaze,
    },
    .{
        .name = "weather_set_lightning",
        .doc = "Sets how many times a minute lightning strikes, on average, from 0 to 60. Without it, or at -1, there is as much as what falls needs.",
        .sides = .server,
        .params = &.{.{ .name = "per_minute", .type = .number }},
        .result = null,
        .impl = weatherSetLightning,
    },
    .{
        .name = "weather_set_precipitation",
        .doc = "Has something fall everywhere: the name of a particle effect file in a module's effects folder, without .zon, and how much from 0 to 1. An empty name is nothing.",
        .sides = .server,
        .params = &.{ .{ .name = "name", .type = .string }, .{ .name = "amount", .type = .number } },
        .result = null,
        .impl = weatherSetPrecipitation,
    },
    .{
        .name = "snow_press",
        .doc = "Presses a hollow into the snow on the ground at a point on it, for all players: its width and length, m, where its length points, how much of the snow it takes away, and how much of that piles up round it, both 0 to 1. Does nothing where no snow lies; new snow fills it in.",
        .sides = .server,
        .params = &.{ .{ .name = "position", .type = .vec3 }, .{ .name = "width", .type = .number }, .{ .name = "length", .type = .number }, .{ .name = "direction", .type = .vec3 }, .{ .name = "depth", .type = .number }, .{ .name = "rim", .type = .number } },
        .result = null,
        .impl = snowPress,
    },
    .{
        .name = "snow_blast",
        .doc = "Blows the snow away round a point, which may be in the air, for all players: up to how far, m, how much of the snow there it takes away, and how much of that is strewn round it, both 0 to 1. Takes frost off walls, too. Does nothing where no snow lies; new snow fills it in.",
        .sides = .server,
        .params = &.{ .{ .name = "position", .type = .vec3 }, .{ .name = "radius", .type = .number }, .{ .name = "depth", .type = .number }, .{ .name = "rim", .type = .number } },
        .result = null,
        .impl = snowBlast,
    },
    .{
        .name = "snow_smooth",
        .doc = "Takes every footprint and hollow out of the snow, such as at the start of a round.",
        .sides = .server,
        .params = &.{},
        .result = null,
        .impl = snowSmooth,
    },
    .{
        .name = "event_subscribe",
        .doc = "Calls the handler every time the named event happens, from the next one on.",
        .sides = .both,
        .params = &.{ .{ .name = "event", .type = .string }, .{ .name = "handler", .type = .callback } },
        .result = null,
        .impl = eventSubscribe,
    },
    .{
        .name = "event_raise",
        .doc = "Runs the handlers of the event <module id>.<name> now, in order, with the arguments; a handler returning a boolean or number replaces the first argument for the rest. Returns the first argument as it ends up.",
        .sides = .both,
        .params = &.{.{ .name = "event", .type = .string }},
        .rest = .any,
        .result = .any,
        .impl = eventRaise,
    },
    .{
        .name = "timer_start",
        .doc = "Calls the handler once, on the first tick at least the delay in seconds from now; returns the timer's id.",
        .sides = .both,
        .params = &.{ .{ .name = "delay_seconds", .type = .number }, .{ .name = "handler", .type = .callback } },
        .result = .integer,
        .impl = timerStart,
    },
    .{
        .name = "timer_cancel",
        .doc = "Stops one of this module's timers before it fires; a fired or cancelled one is left alone.",
        .sides = .both,
        .params = &.{.{ .name = "timer", .type = .integer }},
        .result = null,
        .impl = timerCancel,
    },
    .{
        .name = "hud_text",
        .doc = "Draws a line of text on the HUD this frame, pinned to an anchor such as center_top and moved by x, y pixels (right, down); frame handlers only.",
        .sides = .client,
        .params = &.{ .{ .name = "anchor", .type = .string }, .{ .name = "x", .type = .number }, .{ .name = "y", .type = .number }, .{ .name = "text", .type = .string } },
        .result = null,
        .impl = hudText,
    },
    .{
        .name = "effect_play",
        .doc = "Starts a particle effect file at a point in the world, in metres: from a server script for all players, carried by the wind, from a client script for this one. Called on the client, an effect not loaded yet shows nothing the first time.",
        .sides = .both,
        .params = &.{ .{ .name = "path", .type = .string }, .{ .name = "position", .type = .vec3 } },
        .result = null,
        .impl = effectPlay,
    },
    .{
        .name = "weather_show",
        .doc = "Fills the open air round this player's view with a particle effect file's particles, blown by a wind in m/s, in place of what the server's weather has falling.",
        .sides = .client,
        .params = &.{ .{ .name = "path", .type = .string }, .{ .name = "wind", .type = .vec3 } },
        .result = null,
        .impl = weatherShow,
    },
    .{
        .name = "weather_show_end",
        .doc = "Ends what `weather_show` shows, back to the server's weather.",
        .sides = .client,
        .params = &.{},
        .result = null,
        .impl = weatherShowEnd,
    },
    .{
        .name = "sound_play",
        .doc = "Plays a sound, named without its extension, in the center of the stereo field.",
        .sides = .client,
        .params = &.{.{ .name = "path", .type = .string }},
        .result = null,
        .impl = soundPlay,
    },
    .{
        .name = "view_position",
        .doc = "Where the local player's eye was in the last frame drawn, in metres.",
        .sides = .client,
        .params = &.{},
        .result = .vec3,
        .impl = viewPosition,
    },
    .{
        .name = "view_direction",
        .doc = "The unit direction the local player looked in the last frame drawn.",
        .sides = .client,
        .params = &.{},
        .result = .vec3,
        .impl = viewDirection,
    },
    .{
        .name = "view_usable",
        .doc = "What the local player's use would do now, such as Open; nil when there is nothing to use.",
        .sides = .client,
        .params = &.{},
        .result = .string,
        .impl = viewUsable,
    },
    .{
        .name = "input_key",
        .doc = "The name of a key bound to a console line, such as +use; nil when there is none.",
        .sides = .client,
        .params = &.{.{ .name = "line", .type = .string }},
        .result = .string,
        .impl = inputKey,
    },
};

comptime {
    // Every pair of names is compared, a character at a time.
    @setEvalBranchQuota(functions.len * functions.len * 40);
    for (functions, 0..) |function, i| {
        for (functions[0..i]) |earlier| {
            if (std.mem.eql(u8, function.name, earlier.name)) @compileError("duplicate host function " ++ function.name);
        }
        for (function.params) |param| {
            if (param.type == .any) @compileError(function.name ++ ": `any` is for results only");
        }
        if (function.rest == .callback) @compileError(function.name ++ ": `callback` is for `params` only");
        if (function.result == .callback) @compileError(function.name ++ ": `callback` is for parameters only");
    }
}

/// The function named `name`, or null.
pub fn find(name: []const u8) ?*const Function {
    for (&functions) |*function| {
        if (std.mem.eql(u8, function.name, name)) return function;
    }
    return null;
}

/// Checks `args` against the function's `params` and runs it for `caller`.
/// A function of the other side is refused, whatever a runtime bound.
pub fn call(function: *const Function, host: *Host, caller: Caller, args: []const Value) Error!?Value {
    // `both` first: a function of both sides must not need the host's side.
    if (function.sides != .both and !function.sides.has(host.side)) return error.WrongSide;
    const rest_max: usize = if (function.rest == null) 0 else rest_args_max;
    if (args.len < function.params.len or args.len > function.params.len + rest_max) return error.WrongArguments;
    for (function.params, args[0..function.params.len]) |param, arg| {
        if (!arg.is(param.type)) return error.WrongArguments;
    }
    if (function.rest) |rest| {
        for (args[function.params.len..]) |arg| {
            if (!arg.is(rest)) return error.WrongArguments;
        }
    }
    return function.impl(host, caller, args);
}

fn logInfo(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = host;
    log.info(.modules, "{s}: {s}", .{ caller.module_id, args[0].string });
    return null;
}

fn logWarn(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = host;
    log.warn(.modules, "{s}: {s}", .{ caller.module_id, args[0].string });
    return null;
}

fn cvarGet(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const cvar = host.cvars.get(args[0].string) orelse return error.UnknownCvar;
    return switch (cvar.value) {
        .boolean => |b| .{ .boolean = b },
        .integer => |i| .{ .integer = i },
        .floating => |f| .{ .number = f },
        .string => |s| .{ .string = s },
    };
}

fn entityCreate(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = args;
    return .{ .entity = try host.createEntity(caller) };
}

fn entityDestroy(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const entity = args[0].entity;
    if (host.world().ecs.has(entity, .player)) return error.PlayerEntity;
    host.world().ecs.destroy(entity);
    return null;
}

fn entityAlive(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .boolean = host.world().ecs.isAlive(args[0].entity) };
}

/// The movers and the checked index argument.
fn moverArgument(host: *Host, argument: Value) Error!struct { movers: *sim.Movers, index: usize } {
    const movers = if (host.world().movers) |*movers| movers else return error.UnknownMover;
    const index = std.math.cast(usize, argument.integer) orelse return error.UnknownMover;
    if (index >= movers.states.len) return error.UnknownMover;
    return .{ .movers = movers, .index = index };
}

fn moverFind(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const movers = if (host.world().movers) |*movers| movers else return null;
    const index = movers.find(args[0].string) orelse return null;
    return .{ .integer = @intCast(index) };
}

fn moverActivate(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    return .{ .boolean = mover.movers.activate(mover.index, host.world().tick_count) };
}

fn moverProperty(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    const str = mover.movers.definitions[mover.index].properties;
    return mapProperty(host, mover.movers.strings[str.offset..][0..str.len], args[1].string);
}

fn moverCount(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .integer = if (host.world().movers) |movers| @intCast(movers.states.len) else 0 };
}

fn mapEntityArgument(host: *Host, argument: Value) Error!usize {
    const index = std.math.cast(usize, argument.integer) orelse return error.UnknownMapEntity;
    return if (index < host.world().map_entities.items.len) index else error.UnknownMapEntity;
}

fn mapEntityCount(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .integer = @intCast(host.world().map_entities.items.len) };
}

fn mapEntityClass(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .string = host.world().map_entities.class(try mapEntityArgument(host, args[0])) };
}

fn mapEntityProperty(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return mapProperty(host, host.world().map_entities.properties(try mapEntityArgument(host, args[0])), args[1].string);
}

fn mapEntityPropertyName(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const parsed = try parseProperties(host, host.world().map_entities.properties(try mapEntityArgument(host, args[0]))) orelse return null;
    defer parsed.deinit();
    const index = std.math.cast(usize, args[1].integer) orelse return null;
    const names = parsed.value.object.keys();
    return if (index < names.len) .{ .string = try host.keepResultText(names[index]) } else null;
}

/// Something in the map's custom properties, a JSON object; null when there are none. Free with `deinit`.
fn parseProperties(host: *Host, json: []const u8) Error!?std.json.Parsed(std.json.Value) {
    if (json.len == 0) return null;
    const parsed = std.json.parseFromSlice(std.json.Value, host.gpa, json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (parsed.value == .object) return parsed;
    parsed.deinit();
    return null;
}

/// The property `name` among custom properties, if it is a boolean, number, or string.
fn mapProperty(host: *Host, json: []const u8, name: []const u8) Error!?Value {
    const parsed = try parseProperties(host, json) orelse return null;
    defer parsed.deinit();
    return switch (parsed.value.object.get(name) orelse return null) {
        .bool => |b| .{ .boolean = b },
        .integer => |i| .{ .integer = i },
        .float => |f| .{ .number = f },
        .string => |s| .{ .string = try host.keepResultText(s) },
        else => null,
    };
}

fn playerArgument(host: *Host, value: Value) Error!struct { id: sim.PlayerId, state: *sim.PlayerState } {
    if (value.integer < 0 or value.integer >= host.world().players.len) return error.UnknownPlayer;
    const id: sim.PlayerId = @intCast(value.integer);
    return .{ .id = id, .state = host.world().playerState(id) orelse return error.UnknownPlayer };
}

fn playerHealth(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .integer = (try playerArgument(host, args[0])).state.health };
}

fn playerSetHealth(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const health = std.math.clamp(args[1].integer, std.math.minInt(i16), std.math.maxInt(i16));
    (try playerArgument(host, args[0])).state.health = @intCast(health);
    return null;
}

fn playerAlive(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .boolean = !(try playerArgument(host, args[0])).state.dead };
}

fn playerKill(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const player = try playerArgument(host, args[0]);
    if (player.state.dead) return error.WrongLifeState;
    host.world().kill(player.id, @intCast(std.math.clamp(args[1].integer, -1, std.math.maxInt(i32))));
    return null;
}

fn playerRespawn(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const player = try playerArgument(host, args[0]);
    if (!player.state.dead) return error.WrongLifeState;
    host.world().respawn(player.id);
    return null;
}

fn playerGiveWeapon(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const player = try playerArgument(host, args[0]);
    const index = host.world().weapons.find(args[1].string) orelse return error.UnknownWeapon;
    sim.firing.give(&player.state.weapon, index, host.world().weapons.get(index).?);
    return null;
}

fn playerWeapon(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const player = try playerArgument(host, args[0]);
    const definition = host.world().weapons.get(player.state.weapon.inHand().weapon -% 1) orelse return null;
    return .{ .string = sim.WeaponDefinition.text(&definition.name) };
}

fn playerEyePosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const state = (try playerArgument(host, args[0])).state;
    const height = sim.crouch.eyeHeight(&host.world().movement, state.crouch_amount);
    return .{ .vec3 = state.position.add(.{ .x = 0, .y = height, .z = 0 }) };
}

fn playerViewDirection(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const id = (try playerArgument(host, args[0])).id;
    return .{ .vec3 = host.world().players[id].?.input.viewDirection() }; // `playerArgument` found the slot taken
}

fn playerHandPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const hand = host.world().handState((try playerArgument(host, args[0])).id) orelse return null;
    return .{ .vec3 = hand.position };
}

fn playerHandPrimed(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const hand = host.world().handState((try playerArgument(host, args[0])).id) orelse return null;
    return .{ .boolean = hand.kind == .lets_go_primed or hand.kind == .holds_primed };
}

fn playerHasHands(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const id = (try playerArgument(host, args[0])).id;
    return .{ .boolean = host.world().players[id].?.input.hand.isHand() }; // `playerArgument` found the slot taken
}

fn playerThrowStrength(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const id = (try playerArgument(host, args[0])).id;
    const hand = host.world().players[id].?.input.hand;
    if (hand.isHand()) return null;
    return .{ .number = if (hand.kind == .throws) hand.strength() else 1 };
}

fn playerHandBody(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .entity = host.world().bodyAtHand((try playerArgument(host, args[0])).id) orelse return null };
}

fn playerTakeWeapon(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const player = try playerArgument(host, args[0]);
    const index = host.world().weapons.find(args[1].string) orelse return error.UnknownWeapon;
    const rounds_max = std.math.maxInt(u16);
    const magazine: u16 = @intCast(std.math.clamp(args[2].integer, 0, rounds_max));
    const reserve: u16 = @intCast(std.math.clamp(args[3].integer, 0, rounds_max));
    sim.firing.take(&player.state.weapon, index, host.world().weapons.get(index).?, magazine, reserve, args[4].boolean);
    return null;
}

fn playerWeaponMagazine(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .integer = (try carriedWeapon(host, args) orelse return null).magazine };
}

fn playerWeaponReserve(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .integer = (try carriedWeapon(host, args) orelse return null).reserve };
}

/// What the player of `args[0]` carries of the weapon named by `args[1]`.
fn carriedWeapon(host: *Host, args: []const Value) Error!?*const sim.WeaponState.Carried {
    const player = try playerArgument(host, args[0]);
    const index = host.world().weapons.find(args[1].string) orelse return error.UnknownWeapon;
    const carried = player.state.weapon.carried(@intCast(host.world().weapons.get(index).?.stats.slot));
    return if (carried.weapon == index + 1) carried else null;
}

fn playerSetOffWeapon(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const world = host.world();
    sim.firing.setOff(&(try playerArgument(host, args[0])).state.weapon, &world.weapons, world.tickSeconds());
    return null;
}

fn moverBreak(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    host.world().breakMover(mover.index);
    return null;
}

fn moverRestore(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    return .{ .boolean = host.world().restoreMover(mover.index) };
}

fn entityPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    if (host.world().ecs.get(args[0].entity, .body)) |body| return .{ .vec3 = body.position };
    const state = host.world().ecs.get(args[0].entity, .player_state) orelse return null;
    return .{ .vec3 = state.position };
}

fn entitySetPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const world = host.world();
    const position = try finite(args[1].vec3);
    if (world.bodies) |*bodies| {
        if (bodies.setPosition(&world.ecs, args[0].entity, position)) return null;
    }
    (try playerState(host, args[0].entity)).position = position;
    return null;
}

fn entityVelocity(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    if (host.world().ecs.get(args[0].entity, .body)) |body| return .{ .vec3 = body.velocity };
    const state = host.world().ecs.get(args[0].entity, .player_state) orelse return null;
    return .{ .vec3 = state.velocity };
}

fn entitySetVelocity(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const world = host.world();
    const velocity = try finite(args[1].vec3);
    if (world.bodies) |*bodies| {
        if (bodies.setVelocity(&world.ecs, args[0].entity, velocity)) return null;
    }
    (try playerState(host, args[0].entity)).velocity = velocity;
    return null;
}

fn bodySpawnThrown(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const world = host.world();
    if (world.bodies == null) return error.NoBodies;
    const kind = world.body_kinds.find(args[0].string) orelse return error.UnknownBody;
    const id = (try playerArgument(host, args[1])).id;
    const release = world.release(id) orelse return error.NothingLetGo;
    const entity = try host.createEntity(caller);
    world.spawnThrown(entity, kind, id, &release) catch |err| switch (err) {
        error.OutOfMemory => {
            world.ecs.destroy(entity);
            return error.OutOfMemory;
        },
        error.StaleEntity => unreachable, // just created
    };
    return .{ .entity = entity };
}

fn bodySpawn(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const world = host.world();
    const bodies = if (world.bodies) |*bodies| bodies else return error.NoBodies;
    const kind = world.body_kinds.find(args[0].string) orelse return error.UnknownBody;
    const position = try finite(args[1].vec3);
    const velocity = try finite(args[2].vec3);
    const entity = try host.createEntity(caller);
    bodies.spawn(&world.ecs, entity, kind, world.body_kinds.get(kind).?, .{ .position = position }, .{ .velocity = velocity }) catch |err| switch (err) {
        error.OutOfMemory => {
            world.ecs.destroy(entity);
            return error.OutOfMemory;
        },
        error.StaleEntity => unreachable, // just created
    };
    return .{ .entity = entity };
}

/// `vector`, refused when the physics or the wire could not hold it.
fn skySetSun(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    const sun = &(try firstLayer(&sky, .sun)).sun;
    sun.direction = args[0].vec3;
    sun.color = rgb(args[1].vec3);
    sun.strength = @floatCast(args[2].number);
    return setSky(host, sky);
}

fn skySetAir(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    const atmosphere = &(try firstLayer(&sky, .atmosphere)).atmosphere;
    atmosphere.air_color = rgb(args[0].vec3);
    atmosphere.haze = @floatCast(args[1].number);
    return setSky(host, sky);
}

fn skySetGround(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try firstLayer(&sky, .atmosphere)).atmosphere.ground_color = rgb(args[0].vec3);
    return setSky(host, sky);
}

fn skyClear(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return setSky(host, .of(&.{}));
}

fn skyAddAtmosphere(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return addSkyLayer(host, .ofAtmosphere(.{
        .air_color = rgb(args[0].vec3),
        .haze = @floatCast(args[1].number),
        .ground_color = rgb(args[2].vec3),
    }));
}

fn skyAddImage(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const name = args[0].string;
    if (!sim.Sky.isImageName(name)) return error.InvalidSky;
    const rotation = args[1].vec3;
    return addSkyLayer(host, .ofImage(.{
        .name = sim.Sky.paddedImageName(name),
        .yaw_degrees = rotation.x,
        .pitch_degrees = rotation.y,
        .roll_degrees = rotation.z,
        .tint = rgb(args[2].vec3),
        .opacity = @floatCast(args[3].number),
    }));
}

fn skyAddSun(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return addSkyLayer(host, .ofSun(.{
        .direction = args[0].vec3,
        .color = rgb(args[1].vec3),
        .strength = @floatCast(args[2].number),
    }));
}

fn skySetImageMipmaps(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try skyLayer(&sky, args[0].integer, .image)).image.mipmaps = @intFromBool(args[1].boolean);
    return setSky(host, sky);
}

fn skySetImageRemoveSun(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try skyLayer(&sky, args[0].integer, .image)).image.remove_sun = @intFromBool(args[1].boolean);
    return setSky(host, sky);
}

fn skySetSunFollowImage(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try skyLayer(&sky, args[0].integer, .sun)).sun.follow_image = @intFromBool(args[1].boolean);
    return setSky(host, sky);
}

fn skySetSunSize(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try skyLayer(&sky, args[0].integer, .sun)).sun.angular_diameter_degrees = @floatCast(args[1].number);
    return setSky(host, sky);
}

fn skySetSunShadows(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var sky = host.world().sky;
    (try skyLayer(&sky, args[0].integer, .sun)).sun.casts_shadows = @intFromBool(args[1].boolean);
    return setSky(host, sky);
}

/// Adds `layer` in front of the world's sky's layers; returns its index.
fn addSkyLayer(host: *Host, layer: sim.Sky.Layer) Error!?Value {
    var sky = host.world().sky;
    if (sky.layer_count >= sim.Sky.layers_max) return error.SkyFull;
    const index = sky.layer_count;
    sky.layers[index] = layer;
    sky.layer_count += 1;
    _ = try setSky(host, sky);
    return .{ .integer = index };
}

/// `sky`'s layer `index`, which must be of `kind`.
fn skyLayer(sky: *sim.Sky, index: i64, kind: sim.Sky.Kind) Error!*sim.Sky.Layer {
    if (index < 0 or index >= sky.layer_count) return error.UnknownSkyLayer;
    const layer = &sky.layers[@intCast(index)];
    if (layer.kind != kind) return error.UnknownSkyLayer;
    return layer;
}

/// `sky`'s first layer of `kind`.
fn firstLayer(sky: *sim.Sky, kind: sim.Sky.Kind) Error!*sim.Sky.Layer {
    for (sky.layers[0..@min(sky.layer_count, sim.Sky.layers_max)]) |*layer| {
        if (layer.kind == kind) return layer;
    }
    return error.UnknownSkyLayer;
}

fn rgb(vector: Vec3) [3]f32 {
    return .{ vector.x, vector.y, vector.z };
}

/// Makes `sky` the world's when it is valid; the server sends it on after the tick.
fn setSky(host: *Host, sky: sim.Sky) Error!?Value {
    sky.validate() catch return error.InvalidSky;
    host.world().sky = sky;
    return null;
}

fn weatherTemperature(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .number = host.world().weather.temperature };
}

fn weatherSetTemperature(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.temperature = @floatCast(args[0].number);
    return setWeather(host, weather);
}

fn weatherSetWind(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.wind = args[0].vec3;
    return setWeather(host, weather);
}

fn weatherSetGustiness(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.gustiness = @floatCast(args[0].number);
    return setWeather(host, weather);
}

fn weatherSetClouds(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.clouds = @floatCast(args[0].number);
    return setWeather(host, weather);
}

fn weatherSetHaze(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.haze = @floatCast(args[0].number);
    return setWeather(host, weather);
}

fn weatherSetLightning(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    var weather = host.world().weather;
    weather.lightning = @floatCast(args[0].number);
    return setWeather(host, weather);
}

fn weatherSetPrecipitation(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    if (!sim.Weather.isPrecipitationName(args[0].string)) return error.InvalidWeather;
    var weather = host.world().weather;
    weather.precipitation = sim.Weather.paddedPrecipitationName(args[0].string);
    weather.precipitation_amount = @floatCast(args[1].number);
    return setWeather(host, weather);
}

fn snowPress(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const direction = args[3].vec3;
    const turn = std.math.atan2(direction.x, direction.z) / std.math.tau;
    host.world().pressSnow(.{
        .position = args[0].vec3,
        .half_width = @floatCast(args[1].number / 2),
        .half_length = @floatCast(args[2].number / 2),
        .turn = turn - @floor(turn),
        .share = @floatCast(args[4].number),
        .rim = @floatCast(args[5].number),
    }) catch return error.InvalidPrint;
    return null;
}

fn snowBlast(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    host.world().pressSnow(.{
        .position = args[0].vec3,
        .half_width = @floatCast(args[1].number),
        .half_length = @floatCast(args[1].number),
        .share = @floatCast(args[2].number),
        .rim = @floatCast(args[3].number),
        .shape = .blast,
    }) catch return error.InvalidPrint;
    return null;
}

fn snowSmooth(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    host.world().snow_prints.clear();
    return null;
}

/// Makes `weather` the world's when it is valid; the server sends it on after the tick.
fn setWeather(host: *Host, weather: sim.Weather) Error!?Value {
    weather.validate() catch return error.InvalidWeather;
    host.world().weather = weather;
    return null;
}

fn finite(vector: Vec3) Error!Vec3 {
    if (!std.math.isFinite(vector.x) or !std.math.isFinite(vector.y) or !std.math.isFinite(vector.z)) return error.NotFinite;
    return vector;
}

/// The entity's `player_state`, added at its defaults when missing.
fn playerState(host: *Host, entity: sim.Entity) Error!*sim.PlayerState {
    if (host.world().ecs.get(entity, .player_state)) |state| return state;
    host.world().ecs.add(entity, .player_state, .{}) catch |err| return switch (err) {
        error.StaleEntity => error.StaleEntity,
        error.OutOfMemory => error.OutOfMemory,
    };
    return host.world().ecs.get(entity, .player_state).?;
}

fn eventSubscribe(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const name = args[0].string;
    if (std.mem.indexOfScalar(u8, name, module_event_separator) != null) {
        try host.subscribeModuleEvent(caller, name, args[1].callback);
        return null;
    }
    const event = std.meta.stringToEnum(Event, name) orelse return error.UnknownEvent;
    if (!event.sides().has(host.side)) return error.EventOnOtherSide;
    try host.subscribe(caller, event, args[1].callback);
    return null;
}

fn eventRaise(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const name = args[0].string;
    const own_name = name.len > caller.module_id.len + 1 and
        std.mem.startsWith(u8, name, caller.module_id) and
        name[caller.module_id.len] == module_event_separator;
    if (!own_name) return error.ForeignEvent;
    return try host.raiseModuleEvent(name, args[1..]);
}

fn timerStart(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const delay_seconds = args[0].number;
    if (!(delay_seconds >= 0 and delay_seconds <= timer_delay_seconds_max)) return error.InvalidTimerDelay;
    return .{ .integer = try host.startTimer(caller, delay_seconds, args[1].callback) };
}

fn timerCancel(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    host.cancelTimer(caller, args[0].integer);
    return null;
}

fn hudText(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    if (!host.in_frame) return error.NotInFrame;
    const anchor = std.meta.stringToEnum(Presentation.Anchor, args[0].string) orelse return error.UnknownAnchor;
    host.side.client.presentation.hudText(.{
        .anchor = anchor,
        .offset = .{ @floatCast(args[1].number), @floatCast(args[2].number) },
        .text = args[3].string,
    });
    return null;
}

fn effectPlay(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    switch (host.side) {
        .client => |*client| client.presentation.effectPlay(args[0].string, args[1].vec3),
        .server => host.world().playEffect(try .init(args[0].string, args[1].vec3)),
    }
    return null;
}

fn weatherShow(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const wind = args[1].vec3;
    if (!std.math.isFinite(wind.x) or !std.math.isFinite(wind.y) or !std.math.isFinite(wind.z)) return error.NotFinite;
    host.side.client.presentation.weatherShow(.{ .path = args[0].string, .wind = wind });
    return null;
}

fn weatherShowEnd(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    host.side.client.presentation.weatherShow(null);
    return null;
}

fn soundPlay(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    host.side.client.presentation.soundPlay(args[0].string);
    return null;
}

fn viewPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .vec3 = host.side.client.presentation.view().position };
}

fn viewDirection(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .vec3 = host.side.client.presentation.view().direction };
}

fn viewUsable(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    _ = args;
    return .{ .string = host.side.client.presentation.usable() orelse return null };
}

fn inputKey(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .string = host.side.client.presentation.boundKey(args[0].string) orelse return null };
}

const testing = std.testing;

test "values match their own type, and any matches only the plain kinds" {
    const entity: Value = .{ .entity = .{ .index = 1, .generation = 2 } };
    try testing.expect(entity.is(.entity));
    try testing.expect(!entity.is(.any));
    try testing.expect(!entity.is(.integer));
    try testing.expect((Value{ .number = 1 }).is(.any));
    try testing.expect(!(Value{ .integer = 1 }).is(.number));
}

test "rest arguments are counted and checked by type" {
    const function: Function = .{
        .name = "test",
        .doc = "",
        .sides = .both,
        .params = &.{.{ .name = "first", .type = .string }},
        .rest = .integer,
        .result = null,
        .impl = struct {
            fn run(host: *Host, caller: Caller, args: []const Value) Error!?Value {
                _ = host;
                _ = caller;
                return .{ .integer = @intCast(args.len) };
            }
        }.run,
    };
    var host: Host = undefined;
    const caller: Caller = .{ .module_id = "", .runtime = undefined };
    const text: Value = .{ .string = "" };
    const one: Value = .{ .integer = 1 };
    try testing.expectEqual(3, (try call(&function, &host, caller, &.{ text, one, one })).?.integer);
    try testing.expectEqual(1, (try call(&function, &host, caller, &.{text})).?.integer);
    try testing.expectError(error.WrongArguments, call(&function, &host, caller, &.{ text, text }));
    try testing.expectError(error.WrongArguments, call(&function, &host, caller, &.{}));
    const too_many: [rest_args_max + 2]Value = @splat(text);
    try testing.expectError(error.WrongArguments, call(&function, &host, caller, &too_many));
}
