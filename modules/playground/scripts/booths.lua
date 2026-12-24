-- Where the booths of maps/playground.blend are, for both scripts. The
-- numbers are those of assets/dev/playground.py, which builds the map.
local street_half_width = 6
local pitch = 10
local first_booth = -30

local booths = {}

-- The point `right`, `into`, and `up` metres from the middle of the front of
-- a booth, as seen from the street: slot 0 is nearest the start, and a booth
-- two slots wide has its middle at a half.
function booths.at(side, slot, right, into, up)
    local toward_right_side = side == "right"
    local middle = first_booth + pitch * slot
    return {
        x = (toward_right_side and 1 or -1) * (street_half_width + into),
        y = up,
        z = middle + (toward_right_side and -right or right),
    }
end

-- A direction as a booth's `right`, `into`, and `up` have it.
function booths.toward(side, right, into, up)
    local toward_right_side = side == "right"
    return {
        x = (toward_right_side and 1 or -1) * into,
        y = up,
        z = toward_right_side and -right or right,
    }
end

return booths
