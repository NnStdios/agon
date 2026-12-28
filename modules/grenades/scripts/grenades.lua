-- Hands every player grenades, turns each throw into a physics body, and
-- takes the body away when its fuse ends. See doc/HOST_API.md.
local weapon = "grenade"
local body = "grenade"
local burst = "/effects/grenade_burst.zon"
-- The hardest throw, m/s. Grenades fall as fast as players do, which is
-- faster than in CS 1.6, so this is higher than its 14 m/s to reach as far.
local throw_speed_max = 22
-- A throw aims this far above the view, degrees, as in CS 1.6.
local throw_lift_degrees = 10
-- Degrees between a throw straight down, which has no speed, and the
-- shallowest throw at full speed: a level view throws at 80% of it.
local throw_full_speed_degrees = 125
-- How far below the eye a grenade starts, m. It must stay inside the
-- thrower's own box, or a throw against a wall would start behind it.
local throw_drop = 0.1
-- Time from the throw until the grenade is gone, s.
local fuse_seconds = 1.5
-- How long one dropped with its pin in lies about, s.
local dud_seconds = 20

-- What a grenade does to the snow round it: how far, m, and how much of what
-- it blows away is strewn round.
local blast_radius = 1.9
local blast_strewn = 0.5

local entities = {}

local function give(player)
    agon.player_give_weapon(player, weapon)
end

-- The velocity of a throw by a player looking along `direction`.
local function throwVelocity(direction)
    local down = -math.deg(math.asin(math.max(-1, math.min(1, direction.y))))
    local share = (down < 0) and (90 - throw_lift_degrees) / 90 or (90 + throw_lift_degrees) / 90
    local thrown_down = down * share - throw_lift_degrees
    local speed = throw_speed_max * math.min(1, (90 - thrown_down) / throw_full_speed_degrees)
    local yaw = math.atan(direction.x, direction.z)
    local pitch = math.rad(-thrown_down)
    return {
        x = math.sin(yaw) * math.cos(pitch) * speed,
        y = math.sin(pitch) * speed,
        z = math.cos(yaw) * math.cos(pitch) * speed,
    }
end

agon.event_subscribe("player_joined", function(player, entity)
    entities[player] = entity
    give(player)
end)

agon.event_subscribe("player_left", function(player)
    entities[player] = nil
end)

agon.event_subscribe("player_spawned", give)

-- Where a grenade leaves `player`, how fast, and whether it goes off: out of
-- their hand if they threw it themselves, else as in CS 1.6.
local function throwOf(player)
    local velocity = agon.player_throw_velocity(player)
    if velocity then
        return agon.player_throw_position(player), velocity, agon.player_throw_primed(player)
    end
    local start = agon.player_eye_position(player)
    start.y = start.y - throw_drop
    return start, throwVelocity(agon.player_view_direction(player)), true
end

agon.event_subscribe("player_fired", function(player)
    if agon.player_weapon(player) ~= weapon then return end
    local start, velocity, goes_off = throwOf(player)
    local carried = agon.entity_velocity(entities[player])
    if carried then
        velocity.x, velocity.y, velocity.z = velocity.x + carried.x, velocity.y + carried.y, velocity.z + carried.z
    end
    local grenade = agon.body_spawn(body, start, velocity)
    agon.timer_start(goes_off and fuse_seconds or dud_seconds, function()
        local position = agon.entity_position(grenade)
        if goes_off and position then
            agon.effect_play(burst, position)
            agon.snow_blast(position, blast_radius, 1, blast_strewn)
        end
        agon.entity_destroy(grenade)
    end)
end)
