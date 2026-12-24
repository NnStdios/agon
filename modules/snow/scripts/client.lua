-- Snowfall on every map, for a server that lists this module or another
-- that depends on it. See "Weather" in doc/HOST_API.md.

-- Metres per second, y up.
local wind = { x = 0.8, y = 0, z = 0.3 }

agon.weather_set("/effects/snow.zon", wind)
