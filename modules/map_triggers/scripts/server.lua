-- Links things of the map by name: a button, a broken crate, or an area that
-- noticed a player sets off everything whose `targetname` is its `target`.
-- See "Buttons and triggers" in doc/MAPS.md. The classes and what they do are
-- Counter-Strike 1.6's.
local default_repeat_seconds = 0.2
local start_seconds = 0.1
local clones_itself = 1

-- By `targetname`, lists of what has it.
local movers_named, entities_named = {}, {}
-- By entity of the map.
local removed, resting, players_inside = {}, {}, {}

local function add(named, name, index)
    if not name or name == "" then return end
    named[name] = named[name] or {}
    table.insert(named[name], index)
end

-- Whole numbers in a map may be text.
local function seconds(property, index, name)
    return math.max(tonumber(property(index, name)) or 0, 0)
end

local function after(delay, action)
    if delay > 0 then agon.timer_start(math.min(delay, 86400), action) else action() end
end

local setOffNamed

local function removeNamed(name)
    for _, mover in ipairs(movers_named[name] or {}) do agon.mover_break(mover) end
    for _, entity in ipairs(entities_named[name] or {}) do removed[entity] = true end
end

-- What the mover or entity `index`, read with `property`, is linked to.
local function setOffTargets(property, index)
    local target, removes = property(index, "target"), property(index, "killtarget")
    after(seconds(property, index, "delay"), function()
        if removes then removeNamed(removes) end
        if target then setOffNamed(target) end
    end)
end

-- Its own properties are names, each with the seconds until that one is set off.
local function runManager(entity)
    if resting[entity] then return end
    local last, index = 0, 0
    while true do
        local key = agon.map_entity_property_name(entity, index)
        if not key then break end
        -- Editors tell two of one name apart by a `#` and a number.
        local name = key:gsub("#.*", "")
        if movers_named[name] or entities_named[name] then
            local delay = seconds(agon.map_entity_property, entity, key)
            last = math.max(last, delay)
            after(delay, function() setOffNamed(name) end)
        end
        index = index + 1
    end
    local flags = tonumber(agon.map_entity_property(entity, "spawnflags")) or 0
    if last > 0 and flags % 2 ~= clones_itself then
        resting[entity] = true
        agon.timer_start(last, function() resting[entity] = nil end)
    end
end

setOffNamed = function(name)
    for _, mover in ipairs(movers_named[name] or {}) do
        if agon.mover_property(mover, "class") == "breakable" then agon.mover_break(mover) else agon.mover_activate(mover) end
    end
    for _, entity in ipairs(entities_named[name] or {}) do
        local class = agon.map_entity_class(entity)
        if removed[entity] then
            -- Gone from the map.
        elseif class == "trigger_relay" then
            setOffTargets(agon.map_entity_property, entity)
        elseif class == "multi_manager" then
            runManager(entity)
        end
    end
end

-- Sets off an area someone is in, and again as long as anyone is.
local function notice(area)
    if removed[area] or resting[area] or (players_inside[area] or 0) == 0 then return end
    local class = agon.map_entity_class(area)
    if class ~= "trigger_multiple" and class ~= "trigger_once" then return end
    local wait = tonumber(agon.map_entity_property(area, "wait")) or 0
    if class == "trigger_once" or wait < 0 then
        removed[area] = true
    else
        resting[area] = true
        agon.timer_start(wait > 0 and wait or default_repeat_seconds, function()
            resting[area] = nil
            notice(area)
        end)
    end
    setOffTargets(agon.map_entity_property, area)
end

agon.event_subscribe("area_entered", function(area)
    players_inside[area] = (players_inside[area] or 0) + 1
    notice(area)
end)

agon.event_subscribe("area_left", function(area)
    players_inside[area] = math.max((players_inside[area] or 0) - 1, 0)
end)

-- One that comes back by itself sets off its targets only on its way there.
agon.event_subscribe("mover_arrived", function(mover, at_far_end)
    if at_far_end or agon.mover_property(mover, "class") == "elevator" then setOffTargets(agon.mover_property, mover) end
end)

agon.event_subscribe("mover_broken", function(mover) setOffTargets(agon.mover_property, mover) end)

for mover = 0, agon.mover_count() - 1 do
    add(movers_named, agon.mover_property(mover, "targetname"), mover)
end
for entity = 0, agon.map_entity_count() - 1 do
    add(entities_named, agon.map_entity_property(entity, "targetname"), entity)
    if agon.map_entity_class(entity) == "trigger_auto" then
        agon.timer_start(start_seconds, function() setOffTargets(agon.map_entity_property, entity) end)
    end
end
