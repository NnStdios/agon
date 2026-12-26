-- What only shows on the playground: effects that loop in the particle booth
-- while the player is near enough to see.
local booths = require("scripts.booths")

local particles = { side = "left", slot = 2 }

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

local function distance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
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
end)

