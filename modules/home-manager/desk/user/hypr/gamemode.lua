-- Game mode (custom.desk.gaming): DP-2 off, animations and blur off, while
-- Feral GameMode has a session. desk-gamemode (a user service) debounces
-- gamemoded's clients into $XDG_RUNTIME_DIR/desk/gamemode.json; this reads
-- that file whenever the config loads, so a reload keeps Game mode on, and
-- desk-gamemode turns it on with `desk_game_mode.on()` over `hyprctl eval`
-- and off with a config reload, which brings back DP-2, animations and blur
-- from the other files.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if not ok or type(host) ~= "table" then
    host = {}
end
if not host.gaming then
    return
end

-- desk-gamemode writes the file with json.dump, which puts one space after
-- each colon; the pattern takes any.
local function active()
    local runtime = os.getenv("XDG_RUNTIME_DIR")
    local f = runtime and io.open(runtime .. "/desk/gamemode.json", "r")
    if not f then
        return false
    end
    local text = f:read("a") or ""
    f:close()
    return text:find('"active"%s*:%s*true') ~= nil
end

local function on()
    hl.monitor({ output = "DP-2", disabled = true })
    hl.config({ animations = { enabled = false }, decoration = { blur = { enabled = false } } })
end

if active() then
    on()
end

desk_game_mode = {
    on = function()
        on()
        -- Hyprland applies a monitor rule at the monitor's next frame; a
        -- notification schedules one on every monitor
        -- (NotificationOverlay.cpp), which an idle DP-2 would not render for
        -- a while.
        hl.notification.create({ text = "Game mode: DP-2 off", duration = 2000 })
    end,
}
