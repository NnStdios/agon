-- Hands every player a loadout when they join and each time they come back.
local loadout = { "knife", "pistol", "rifle" }

local function equip(player)
    for _, weapon in ipairs(loadout) do
        agon.player_give_weapon(player, weapon)
    end
end

agon.event_subscribe("player_joined", equip)
agon.event_subscribe("player_spawned", equip)
