-- This host's input settings (custom.desk) from the generated host.lua,
-- loaded as in monitors.lua. Without it, the traditional scroll direction.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if not ok or type(host) ~= "table" then
    host = {}
end

hl.config({
    input = {
        kb_layout    = "us",
        repeat_delay = 500,
        repeat_rate  = 33,
        -- Hovering does not take keyboard focus; clicking does.
        follow_mouse = 2,
        -- Touchpads only; mice follow input.natural_scroll, left at its
        -- default.
        touchpad = {
            natural_scroll = host.naturalScroll == true,
        },
    },
})
