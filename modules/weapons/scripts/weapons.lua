-- Hands every player a loadout when they join and each time they come back,
-- and has what they drop or throw lie about until somebody takes it: by hand
-- in a headset, or else by walking over it without one of its kind.
-- Every weapon has a body of the same name in bodies.zon.
local loadout = { "knife", "pistol", "rifle" }
-- The most that lie about; the oldest goes first.
local loose_max = 48
-- How long after it was dropped nobody takes one by walking over it, s.
local untaken_seconds = 1
-- How near a player's middle it has to lie for that, m, and how far below or above their feet.
local walk_reach = 0.75
local below_feet = 0.5
local above_feet = 1.6
-- How many ticks apart that is looked at.
local look_ticks = 8

-- Every weapon that lies or flies about, the oldest first.
local loose = {}
-- The entity of every player.
local entities = {}
local ticks = 0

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

local function take(player, thing)
    takeAway(thing)
    local carried = agon.player_weapon_reserve(player, thing.weapon) or 0
    agon.player_take_weapon(player, thing.weapon, thing.magazine, math.max(carried, thing.reserve), false)
end

local function isUnderfoot(thing, feet)
    local at = agon.entity_position(thing.entity)
    if not at or at.y < feet.y - below_feet or at.y > feet.y + above_feet then return false end
    return (at.x - feet.x) ^ 2 + (at.z - feet.z) ^ 2 < walk_reach ^ 2
end

local function walkOver(player, entity)
    if not agon.player_alive(player) or agon.player_has_hands(player) then return end
    local feet = agon.entity_position(entity)
    for _, thing in ipairs(loose) do
        if thing.ready and not agon.player_weapon_magazine(player, thing.weapon) and isUnderfoot(thing, feet) then
            return take(player, thing)
        end
    end
end

agon.event_subscribe("player_joined", function(player, entity)
    entities[player] = entity
    equip(player)
end)

agon.event_subscribe("player_left", function(player)
    entities[player] = nil
end)

agon.event_subscribe("player_spawned", equip)

agon.event_subscribe("weapon_dropped", function(player, weapon, magazine, reserve)
    if not isOurs(weapon) then return end
    if #loose == loose_max then takeAway(loose[1]) end
    local thing = { entity = agon.body_spawn_thrown(weapon, player), weapon = weapon, magazine = magazine, reserve = reserve }
    table.insert(loose, thing)
    agon.timer_start(untaken_seconds, function() thing.ready = true end)
end)

agon.event_subscribe("player_grabbed", function(player)
    local entity = agon.player_hand_body(player)
    if not entity then return end
    for _, thing in ipairs(loose) do
        if thing.entity == entity then return take(player, thing) end
    end
end)

agon.event_subscribe("tick", function()
    ticks = ticks + 1
    if #loose == 0 or ticks % look_ticks ~= 0 then return end
    for player, entity in pairs(entities) do
        walkOver(player, entity)
    end
end)
