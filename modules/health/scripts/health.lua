-- Shots hurt, players die and come back, and breakable movers wear out.
-- Player damage first goes through the event "health.damage": see doc/HOST_API.md.
local respawn_seconds = 3
local default_mover_health = 100
local default_blocked_damage = 10
local blocked_interval_seconds = 1
local restore_retry_seconds = 1
local mover_damage = {}
local blocked_recently = {}

local function respawn(player)
    local present, alive = pcall(agon.player_alive, player)
    if present and not alive then agon.player_respawn(player) end
end

local function hurt(player, damage, killer)
    if not agon.player_alive(player) then return end
    damage = math.floor(agon.event_raise("health.damage", damage, player, killer))
    if damage <= 0 or not agon.player_alive(player) then return end
    local health = agon.player_health(player) - damage
    if health > 0 then
        agon.player_set_health(player, health)
        return
    end
    agon.player_kill(player, killer)
    agon.timer_start(respawn_seconds, function() respawn(player) end)
end

agon.event_subscribe("player_shot", function(attacker, victim, damage)
    hurt(victim, damage, attacker)
end)

-- A mover set to keep pressing is blocked again every tick, so hits are spaced in time, not per event.
agon.event_subscribe("mover_blocked", function(mover, player)
    local key = mover .. ":" .. player
    if blocked_recently[key] then return end
    blocked_recently[key] = true
    agon.timer_start(blocked_interval_seconds, function() blocked_recently[key] = nil end)
    hurt(player, agon.mover_property(mover, "blocked_damage") or default_blocked_damage, -1)
end)

-- Waits for whoever stands in the way.
local function restore(mover)
    if agon.mover_restore(mover) then
        mover_damage[mover] = nil
    else
        agon.timer_start(restore_retry_seconds, function() restore(mover) end)
    end
end

agon.event_subscribe("mover_shot", function(mover, _, damage)
    if agon.mover_property(mover, "class") ~= "breakable" or agon.mover_property(mover, "breaks_on_shots") == false then return end
    mover_damage[mover] = (mover_damage[mover] or 0) + damage
    if mover_damage[mover] >= (agon.mover_property(mover, "health") or default_mover_health) then
        agon.mover_break(mover)
        local seconds = agon.mover_property(mover, "restore_seconds")
        if seconds then agon.timer_start(seconds, function() restore(mover) end) end
    end
end)
