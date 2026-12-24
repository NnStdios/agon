-- Says under the crosshair what the use key would do, such as "E  Open".
local below_crosshair = 36

agon.event_subscribe("frame", function()
    local text = agon.view_usable()
    if text then
        agon.hud_text("center_center", 0, below_crosshair, (agon.input_key("+use") or "unbound") .. "  " .. text)
    end
end)
