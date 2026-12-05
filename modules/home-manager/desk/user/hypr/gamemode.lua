-- Game mode (custom.desk.gaming): animations and blur off while
-- Feral GameMode has a session. desk-gamemode (a user service) debounces
-- gamemoded's clients into $XDG_RUNTIME_DIR/desk/gamemode.json; this reads
-- that file whenever the config loads, so a reload keeps Game mode on, and
-- desk-gamemode turns it on with `desk_game_mode.on()` over `hyprctl eval`
-- and off with a config reload, which brings back animations and blur from
-- looknfeel.lua.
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
    hl.config({ animations = { enabled = false }, decoration = { blur = { enabled = false } } })
end

if active() then
    on()
end

desk_game_mode = {
    on = on,
}
