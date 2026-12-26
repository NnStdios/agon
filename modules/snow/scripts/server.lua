-- Snowfall, and air cold enough for it, on every map, for a server that lists
-- this module or another that depends on it. See "Weather" in doc/HOST_API.md.

agon.weather_set_precipitation("snow", 1)
if agon.weather_temperature() >= 0 then
    agon.weather_set_temperature(-5)
end
