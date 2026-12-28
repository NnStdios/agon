-- Hands every player grenades, turns each throw into a physics body, has them
-- go off when their fuse ends, which burns from when they are let go of, and
-- lets hands in a headset pick them up again. See doc/HOST_API.md.
local weapon = "grenade"
local body = "grenade"
local burst = "/effects/grenade_burst.zon"
-- The hardest throw, m/s. Grenades fall as fast as players do, which is
-- faster than in CS 1.6, so this is higher than its 14 m/s to reach as far.
local throw_speed_max = 22
-- The lightest throw by a button, of that speed, as near CS:GO's.
local lightest_share = 0.3
-- A throw aims this far above the view, degrees, as in CS 1.6.
local throw_lift_degrees = 10
-- Degrees between a throw straight down, which has no speed, and the
-- shallowest throw at full speed: a level view throws at 80% of it.
local throw_full_speed_degrees = 125
-- How far below the eye a grenade starts, m. It must stay inside the
-- thrower's own box, or a throw against a wall would start behind it.
local throw_drop = 0.1
-- Time from a throw by a button until the grenade goes off, s.
local fuse_seconds = 1.5
-- The same from when a hand in a headset lets go of one with its pin out, s.
local hand_fuse_seconds = 3
-- How long one dropped with its pin in lies about, s.
local dud_seconds = 20
-- The most a player can pick up beside the one in hand.
local reserve_max = 9

-- What a grenade does to the snow round it: how far, m, and how much of what
-- it blows away is strewn round.
local blast_radius = 1.9
local blast_strewn = 0.5

local entities = {}
-- Every grenade that lies or flies about as `entity`, or is in the hand of
-- `player` who took it up with its fuse burning, until it goes off or its `timer` takes it away.
local loose = {}

local function give(player)
    agon.player_give_weapon(player, weapon)
end

-- The velocity of a throw by a player looking along `direction`, at `share_of_full` of the full speed.
local function throwVelocity(direction, share_of_full)
    local down = -math.deg(math.asin(math.max(-1, math.min(1, direction.y))))
    local share = (down < 0) and (90 - throw_lift_degrees) / 90 or (90 + throw_lift_degrees) / 90
    local thrown_down = down * share - throw_lift_degrees
    local speed = share_of_full * throw_speed_max * math.min(1, (90 - thrown_down) / throw_full_speed_degrees)
    local yaw = math.atan(direction.x, direction.z)
    local pitch = math.rad(-thrown_down)
    return {
        x = math.sin(yaw) * math.cos(pitch) * speed,
        y = math.sin(pitch) * speed,
        z = math.cos(yaw) * math.cos(pitch) * speed,
    }
end

local function forget(grenade)
    agon.timer_cancel(grenade.timer)
    for i, other in ipairs(loose) do
        if other == grenade then
            table.remove(loose, i)
            return
        end
    end
end

local function find(key, value)
    for _, grenade in ipairs(loose) do
        if grenade[key] == value then return grenade end
    end
end

-- Has `grenade` go off, or only vanish if its pin is in, after `seconds`.
local function start(grenade, seconds)
    table.insert(loose, grenade)
    grenade.timer = agon.timer_start(seconds, function()
        local position
        if grenade.player then
            position = agon.player_hand_position(grenade.player)
            agon.player_set_off_weapon(grenade.player)
        else
            position = agon.entity_position(grenade.entity)
            agon.entity_destroy(grenade.entity)
        end
        forget(grenade)
        if grenade.primed and position then
            agon.effect_play(burst, position)
            agon.snow_blast(position, blast_radius, 1, blast_strewn)
        end
    end)
end

-- One in the hand of who died or left is gone with them.
local function dropHeld(player)
    local grenade = find("player", player)
    if grenade then forget(grenade) end
end

agon.event_subscribe("player_joined", function(player, entity)
    entities[player] = entity
    give(player)
end)

agon.event_subscribe("player_left", function(player)
    dropHeld(player)
    entities[player] = nil
end)

agon.event_subscribe("player_died", dropHeld)
agon.event_subscribe("player_spawned", give)

-- Throws one as in CS 1.6, for who has no hands of their own in the game, as
-- hard as `strength` says, from 0 to 1.
local function throwByButton(player, strength)
    local from = agon.player_eye_position(player)
    from.y = from.y - throw_drop
    local velocity = throwVelocity(agon.player_view_direction(player), lightest_share + (1 - lightest_share) * strength)
    local carried = agon.entity_velocity(entities[player])
    if carried then
        velocity.x, velocity.y, velocity.z = velocity.x + carried.x, velocity.y + carried.y, velocity.z + carried.z
    end
    start({ entity = agon.body_spawn(body, from, velocity), primed = true }, fuse_seconds)
end

agon.event_subscribe("player_fired", function(player)
    if agon.player_weapon(player) ~= weapon then return end
    local strength = agon.player_throw_strength(player)
    if strength then return throwByButton(player, strength) end
    local primed = agon.player_hand_primed(player)
    local entity = agon.body_spawn_thrown(body, player)
    local held = find("player", player)
    if held then
        held.player, held.entity = nil, entity
    else
        start({ entity = entity, primed = primed }, primed and hand_fuse_seconds or dud_seconds)
    end
end)

agon.event_subscribe("player_grabbed", function(player)
    local entity = agon.player_hand_body(player)
    local grenade = entity and find("entity", entity)
    if not grenade then return end
    local carried = (agon.player_weapon_magazine(player, weapon) or 0) + (agon.player_weapon_reserve(player, weapon) or 0)
    agon.entity_destroy(entity)
    agon.player_take_weapon(player, weapon, 1, math.min(carried, reserve_max), grenade.primed)
    if grenade.primed then
        grenade.entity, grenade.player = nil, player
    else
        forget(grenade)
    end
end)
