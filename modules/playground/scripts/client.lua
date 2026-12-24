-- What only shows on the playground: effects that loop in the particle booth,
-- and snow in the snow yard, both while the player is near enough to see.
local booths = require("scripts.booths")

local particles = { side = "left", slot = 2 }
-- Two slots wide, so its middle is between them.
local snow = { side = "left", slot = 5.5 }

local effects = {
    { path = "/effects/playground_sparks.zon", at = { -3.5, 2.6, 0.75 }, every_seconds = 0.5 },
    { path = "/effects/playground_smoke.zon", at = { -2.6, 6.6, 1.4 }, every_seconds = 0.2 },
    { path = "/effects/playground_fountain.zon", at = { 1.2, 5.6, 0.95 }, every_seconds = 0.05 },
    { path = "/effects/playground_explosion.zon", at = { -0.9, 3.4, 0.7 }, every_seconds = 4 },
}
local effects_distance = 30

for _, effect in ipairs(effects) do
    effect.position = booths.at(particles.side, particles.slot, table.unpack(effect.at))
    effect.seconds_left = 0
end

local snow_wind = { x = 0.5, y = 0, z = 0.3 }
local snow_middle = booths.at(snow.side, snow.slot, 0, 4.5, 0)
-- Half the yard's size along the map's axes. Snow starts within `near` of it
-- and ends past `far`, so that it does not flicker at the edge.
local snow_half = { x = 4.5, z = 9.8 }
local near, far = 1, 3
local snowing = false

local function distance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

local function distanceToYard(eye)
    return math.max(math.abs(eye.x - snow_middle.x) - snow_half.x, math.abs(eye.z - snow_middle.z) - snow_half.z)
end

agon.event_subscribe("frame", function(seconds)
    local eye = agon.view_position()
    if distance(eye, booths.at(particles.side, particles.slot, 0, 4, 1)) < effects_distance then
        for _, effect in ipairs(effects) do
            effect.seconds_left = effect.seconds_left - seconds
            if effect.seconds_left <= 0 then
                effect.seconds_left = effect.every_seconds
                agon.effect_play(effect.path, effect.position)
            end
        end
    end

    local yard = distanceToYard(eye)
    if not snowing and yard < near then
        snowing = true
        agon.weather_set("/effects/snow.zon", snow_wind)
    elseif snowing and yard > far then
        snowing = false
        agon.weather_clear()
    end
end)

-- The `snow` module starts it everywhere.
agon.weather_clear()
