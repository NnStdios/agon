-- Shots hurt, players die and come back, and breakable movers wear out.
local respawn_seconds = 3
local default_mover_health = 100
local mover_damage = {}

local function hurt(player, damage, killer)
    if not agon.player_alive(player) then return end
    local health = agon.player_health(player) - damage
    if health > 0 then
        agon.player_set_health(player, health)
        return
    end
    agon.player_kill(player, killer)
    agon.timer_start(respawn_seconds, function()
        if not pcall(agon.player_alive, player) then return end
        agon.player_respawn(player)
    end)
end

agon.event_subscribe("player_shot", function(attacker, victim, damage)
    hurt(victim, damage, attacker)
end)

agon.event_subscribe("mover_blocked", function(_, player)
    hurt(player, 10, -1)
end)

agon.event_subscribe("mover_shot", function(mover, _, damage)
    mover_damage[mover] = (mover_damage[mover] or 0) + damage
    if mover_damage[mover] >= (agon.mover_property(mover, "health") or default_mover_health) then
        agon.mover_break(mover)
    end
end)
