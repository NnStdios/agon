-- An example of client scripting: a HUD line drawn every frame, and a puff
-- with a sound a few metres ahead of the view every few seconds.
-- Run it with: sv_modules "weapons health client_example". See doc/HOST_API.md.
local puff_path = "/effects/example_puff.zon"
local puff_sound = "/assets/dev/swing_knife"
local puff_interval_seconds = 4
local puff_distance = 3
local seconds_shown = 0
local puffs = 0

agon.event_subscribe("frame", function(seconds)
    seconds_shown = seconds_shown + seconds
    agon.hud_text("center_top", 0, 24, string.format("client_example: %d s, %d puffs", math.floor(seconds_shown), puffs))
end)

-- The first puff only loads the effect file, so it shows from the second on.
local function puff()
    local eye, forward = agon.view_position(), agon.view_direction()
    agon.effect_play(puff_path, {
        x = eye.x + forward.x * puff_distance,
        y = eye.y + forward.y * puff_distance,
        z = eye.z + forward.z * puff_distance,
    })
    agon.sound_play(puff_sound)
    puffs = puffs + 1
    agon.timer_start(puff_interval_seconds, puff)
end

agon.timer_start(puff_interval_seconds, puff)
agon.log_info("client_example loaded")
