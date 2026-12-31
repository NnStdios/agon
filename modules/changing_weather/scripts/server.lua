-- Weather that changes by itself: fair, cloudy, light and heavy rain, storms,
-- and back, or snow and snowstorms on a map whose `weather` entity has it freeze
-- or that has an `env_snow`. For a server that lists this module; see "Weather" in doc/HOST_API.md.

-- How warm it is on a map that does not say, and on one that only says that it
-- snows, degrees Celsius.
local TEMPERATURE = 14
local TEMPERATURE_SNOWY = -5
-- How far the temperature wanders from the map's, degrees. It never crosses 0,
-- as snow that lies and what players see of each other would change with it.
local TEMPERATURE_SWING = 3
-- How long one sky takes to turn into the next, seconds.
local TURN_SECONDS = { 50, 100 }
local STEP_SECONDS = 1

-- `falls` is what `weather_set_precipitation` takes as its amount, the others
-- what the functions of their names take, with the wind in m/s. `stays` is how
-- long, in seconds, and `next` how likely each other one is to come after it.
local skies = {
    fair = { falls = 0, clouds = 0.15, haze = 0, lightning = 0, wind = 1, gustiness = 0.4, stays = { 240, 540 }, next = { cloudy = 1 } },
    cloudy = { falls = 0, clouds = 0.7, haze = 0.03, lightning = 0, wind = 2, gustiness = 0.5, stays = { 60, 180 }, next = { fair = 2, light = 3 } },
    light = { falls = 0.35, clouds = 0.9, haze = 0.08, lightning = 0, wind = 2.5, gustiness = 0.5, stays = { 100, 240 }, next = { cloudy = 3, heavy = 2 } },
    heavy = { falls = 0.8, clouds = 1, haze = 0.2, lightning = 0.5, wind = 4.5, gustiness = 0.6, stays = { 100, 200 }, next = { light = 3, storm = 2 } },
    storm = { falls = 1, clouds = 1, haze = 0.35, lightning = 5, wind = 10, gustiness = 0.9, stays = { 90, 180 }, next = { heavy = 1 } },
}
-- Blown snow hides more than rain does.
local SNOWSTORM_HAZE = 0.6

local function between(range)
    return range[1] + math.random() * (range[2] - range[1])
end

local function map_temperature()
    for i = 0, agon.map_entity_count() - 1 do
        if agon.map_entity_class(i) == "weather" then
            return agon.map_entity_property(i, "temperature") or TEMPERATURE
        end
        if agon.map_entity_class(i) == "env_snow" then return TEMPERATURE_SNOWY end
    end
    return TEMPERATURE
end

local base = map_temperature()
local freezes = base < 0
local seconds = 0
local swing_start = math.random() * 1000
local wind_start = math.random() * 360

-- Like `skies[name]`, but as it is in this map's cold.
local function sky_named(name)
    local sky = {}
    for key, value in pairs(skies[name]) do sky[key] = value end
    if freezes then
        sky.lightning = 0
        if name == "storm" then sky.haze = SNOWSTORM_HAZE end
    end
    return sky
end

local function after(sky)
    local names, total = {}, 0
    for name, weight in pairs(sky.next) do
        names[#names + 1] = name
        total = total + weight
    end
    table.sort(names)
    local pick = math.random() * total
    for _, name in ipairs(names) do
        pick = pick - sky.next[name]
        if pick <= 0 then return name end
    end
    return names[#names]
end

-- One slow wave on another, -1 to 1, so that it does not look like either.
local function wander(at)
    return 0.6 * math.sin(at / 97) + 0.4 * math.sin(at / 41 + 1)
end

local function apply(sky)
    local temperature = base + TEMPERATURE_SWING * wander(swing_start + seconds)
    if freezes then
        temperature = math.min(temperature, -1)
    else
        temperature = math.max(temperature, 1)
    end
    local toward = math.rad(wind_start + 90 * wander(wind_start + seconds / 3))
    agon.weather_set_temperature(temperature)
    agon.weather_set_precipitation(freezes and "snow" or "rain", sky.falls)
    agon.weather_set_clouds(sky.clouds)
    agon.weather_set_haze(sky.haze)
    agon.weather_set_lightning(sky.lightning)
    agon.weather_set_gustiness(sky.gustiness)
    agon.weather_set_wind({ x = sky.wind * math.sin(toward), y = 0, z = sky.wind * math.cos(toward) })
end

local MIXED = { "falls", "clouds", "haze", "lightning", "wind", "gustiness" }

local function mixed(from, to, share)
    local even = share * share * (3 - 2 * share)
    local sky = {}
    for _, key in ipairs(MIXED) do sky[key] = from[key] + (to[key] - from[key]) * even end
    return sky
end

local starts = { "fair", "cloudy", "light", "heavy" }
local from = sky_named(starts[math.random(#starts)])
local to = from
local turned, turn_seconds = 0, 1
local left = between(from.stays)

local function step()
    seconds = seconds + STEP_SECONDS
    if turned < turn_seconds then
        turned = math.min(turned + STEP_SECONDS, turn_seconds)
    else
        left = left - STEP_SECONDS
        if left <= 0 then
            from, to = to, sky_named(after(to))
            turned, turn_seconds = 0, between(TURN_SECONDS)
            left = between(to.stays)
        end
    end
    apply(mixed(from, to, turned / turn_seconds))
    agon.timer_start(STEP_SECONDS, step)
end

apply(from)
agon.timer_start(STEP_SECONDS, step)
