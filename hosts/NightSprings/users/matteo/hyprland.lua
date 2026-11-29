-- Hyprland 0.57 config. The lid stays closed and two external displays are
-- connected over USB-C.

hl.monitor({ output = "eDP-1", disabled = true })

-- The externals' connector numbers depend on port and boot order, so one
-- rule covers both; "auto" places each to the right of the previous one.
-- cm stays sRGB (also the default) because the display controller refuses
-- BT2020 modes, so wide colour must never be picked.
-- WAIT-FOR closed: aurora-silicon/linux#3570
hl.monitor({ output = "", mode = "preferred", position = "auto", cm = "srgb" })

local function launch(cmd)
    return hl.dsp.exec_cmd("uwsm app -- " .. cmd)
end

hl.bind("SUPER + RETURN", launch("ghostty"))
hl.bind("SUPER + SPACE", hl.dsp.exec_cmd("fuzzel"))
hl.bind("SUPER + W", hl.dsp.window.close())
hl.bind("SUPER + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + T", hl.dsp.window.float({ action = "toggle" }))

for _, dir in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. dir, hl.dsp.focus({ direction = dir }))
    hl.bind("SUPER + SHIFT + " .. dir, hl.dsp.window.swap({ direction = dir }))
end
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

for i = 1, 10 do
    hl.bind("SUPER + " .. i % 10, hl.dsp.focus({ workspace = i }))
    hl.bind("SUPER + SHIFT + " .. i % 10, hl.dsp.window.move({ workspace = i }))
end

hl.bind("SUPER + SHIFT + R", hl.dsp.reload_config())
-- UWSM stops the session's units in order; exiting Hyprland directly would
-- pull the compositor out from under them.
hl.bind("SUPER + SHIFT + ESCAPE", hl.dsp.exec_cmd("uwsm stop"))
