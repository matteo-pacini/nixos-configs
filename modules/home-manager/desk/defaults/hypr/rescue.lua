-- Loaded last by hyprland.lua so a terminal, reload and exit survive any
-- error in bindings.lua. Each key is unbound first because Hyprland runs
-- every bind on a key: a copy of one of these elsewhere would fire twice.
-- Descriptions follow bindings.lua's "<group>: <description>" form for the
-- cheat sheet; this file has its own helper so it does not depend on that one.

local function rescue(group, keys, description, dispatcher, opts)
    opts = opts or {}
    opts.description = group .. ": " .. description
    hl.unbind(keys)
    hl.bind(keys, dispatcher, opts)
end

rescue("Apps", "SUPER + RETURN", "Terminal", hl.dsp.exec_cmd("uwsm app -- ghostty"))
rescue("Session", "SUPER + SHIFT + R", "Reload config", hl.dsp.reload_config())
-- UWSM stops the session's units in order; exiting Hyprland directly would
-- pull the compositor out from under them.
rescue("Session", "SUPER + SHIFT + ESCAPE", "Exit session", hl.dsp.exec_cmd("uwsm stop"))
-- This host's own rescue binds (custom.desk.rescueBindings), from the
-- generated host.lua beside this file. pcall: the file may be missing, and a
-- host.lua that fails to run loads as an empty table. An error in the binds
-- themselves is listed by `hyprctl configerrors`; the binds above are
-- already in place by then.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if ok and type(host) == "table" and type(host.rescue) == "function" then
    host.rescue(rescue)
end
