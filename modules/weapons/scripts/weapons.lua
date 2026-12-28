-- Hands every player a loadout when they join and each time they come back,
-- has what a hand in a headset throws lie about, and lets hands pick it up.
-- Every weapon has a body of the same name in bodies.zon.
local loadout = { "knife", "pistol", "rifle" }
-- How long one lies about before it is back on whoever threw it, s.
local lost_seconds = 30

-- Every weapon that lies or flies about.
local loose = {}

local function equip(player)
    for _, weapon in ipairs(loadout) do
        agon.player_give_weapon(player, weapon)
    end
end

local function isOurs(weapon)
    for _, other in ipairs(loadout) do
        if other == weapon then return true end
    end
    return false
end

local function takeAway(thing)
    agon.entity_destroy(thing.entity)
    for i, other in ipairs(loose) do
        if other == thing then
            table.remove(loose, i)
            return
        end
    end
end

agon.event_subscribe("player_joined", equip)
agon.event_subscribe("player_spawned", equip)

agon.event_subscribe("player_left", function(player)
    for _, thing in ipairs(loose) do
        if thing.owner == player then thing.owner = nil end
    end
end)

agon.event_subscribe("weapon_dropped", function(player, weapon, magazine, reserve)
    if not isOurs(weapon) then return end
    local thing = { entity = agon.body_spawn_thrown(weapon, player), weapon = weapon, magazine = magazine, reserve = reserve, owner = player }
    table.insert(loose, thing)
    thing.timer = agon.timer_start(lost_seconds, function()
        takeAway(thing)
        if thing.owner and not agon.player_weapon_magazine(thing.owner, weapon) then
            agon.player_give_weapon(thing.owner, weapon)
        end
    end)
end)

agon.event_subscribe("player_grabbed", function(player)
    local entity = agon.player_hand_body(player)
    if not entity then return end
    for _, thing in ipairs(loose) do
        if thing.entity == entity then
            agon.timer_cancel(thing.timer)
            takeAway(thing)
            local carried = agon.player_weapon_reserve(player, thing.weapon) or 0
            agon.player_take_weapon(player, thing.weapon, thing.magazine, math.max(carried, thing.reserve), false)
            return
        end
    end
end)
