-- Keeps the playground moving: a live sun in the map's own sky, balls that
-- roll through the ground fog, and balls that bounce down steps.
local booths = require("scripts.booths")

-- The `snow` module, here for its flakes, has it snow everywhere.
agon.weather_set_precipitation("", 0)
agon.weather_set_temperature(15)

local ball = "playground_ball"
local fog = { side = "right", slot = 4 }
local movers = { side = "right", slot = 5 }

local fog_interval_seconds = 5
local steps_interval_seconds = 2
local ball_seconds = 6

-- The map has no sun of its own, as a baked one would keep this one from
-- lighting it. The sv_sky_ cvars bring their own while they are in charge, and
-- letting go of them puts back the sky the map started with, without this one.
local sun_is_up = false
agon.event_subscribe("tick", function()
    local wanted = not agon.cvar_get("sv_sky_override")
    if wanted and not sun_is_up then
        local sun = agon.sky_add_sun({ x = 0.55, y = 0.75, z = -0.35 }, { x = 1, y = 0.96, z = 0.9 }, 3)
        agon.sky_set_sun_shadows(sun, true)
    end
    sun_is_up = wanted
end)

local function throw(booth, right, into, up, velocity)
    local thrown = agon.body_spawn(ball, booths.at(booth.side, booth.slot, right, into, up), velocity)
    agon.timer_start(ball_seconds, function() agon.entity_destroy(thrown) end)
end

-- From one side of the fog, then from the other.
local from = 1
local function rollThroughFog()
    throw(fog, 4.4 * from, 3.6, 0.3, booths.toward(fog.side, -5 * from, 0.5, 0))
    from = -from
    agon.timer_start(fog_interval_seconds, rollThroughFog)
end

local function dropOnSteps()
    throw(movers, 3.7 + 0.6 * math.random(), 4.9, 2.4, booths.toward(movers.side, 0, -0.8, 0))
    agon.timer_start(steps_interval_seconds, dropOnSteps)
end

agon.timer_start(1, rollThroughFog)
agon.timer_start(1, dropOnSteps)

-- Nothing in the hand, to look at things: the fifth slot.
local function emptyHand(player)
    agon.player_give_weapon(player, "empty hand")
end

agon.event_subscribe("player_joined", emptyHand)
agon.event_subscribe("player_spawned", emptyHand)
