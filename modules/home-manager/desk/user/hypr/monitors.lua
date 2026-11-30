-- This host's monitor rules and the workspaces bound to them come from the
-- generated host.lua (custom.desk.monitors), read-only under
-- ~/.local/share/desk like theme.lua and by absolute path for the same
-- reason (see hyprland.lua). pcall: the file is missing if that directory
-- is, and a host.lua that fails to run loads as an empty table; either way
-- every monitor gets its preferred mode.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if ok and type(host) == "table" and type(host.monitors) == "function" then
    host.monitors()
else
    hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })
end
