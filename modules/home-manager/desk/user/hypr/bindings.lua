-- Keybindings, after Omarchy's default/hypr/bindings. Super+K lists them
-- (quickshell/Cheatsheet.qml), from the descriptions given here.

-- Binds `keys` with Hyprland's description "<group>: <description>", which
-- the cheat sheet splits back into a group heading and a row. Groups appear
-- on the sheet in the order of their first bind; binds that share a
-- description share a row. `opts` are hl.bind's options.
local function bind(group, keys, description, dispatcher, opts)
    opts = opts or {}
    opts.description = group .. ": " .. description
    return hl.bind(keys, dispatcher, opts)
end

local function launch(cmd)
    return hl.dsp.exec_cmd("uwsm app -- " .. cmd)
end

-- This host's panels and binds (custom.desk) from the generated host.lua,
-- loaded as in monitors.lua. Without it, only the binds every host has.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if not ok or type(host) ~= "table" then
    host = {}
end
local panels = type(host.panels) == "table" and host.panels or {}

-- Super+Return (terminal), Super+Shift+R (reload) and Super+Shift+Escape
-- (exit) are in rescue.lua.
bind("Apps", "SUPER + SPACE", "App launcher", hl.dsp.exec_cmd("qs ipc call launcher toggle"))
bind("Apps", "SUPER + CTRL + RETURN", "Herdr", launch("herdr-app"))
bind("Apps", "SUPER + SHIFT + B", "Firefox", launch("firefox"))
if host.gaming then
    bind("Apps", "SUPER + SHIFT + S", "Steam", launch("steam"))
end

bind("Windows", "SUPER + W", "Close window", hl.dsp.window.close())
bind("Windows", "SUPER + F", "Fullscreen", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
bind("Windows", "SUPER + T", "Toggle floating", hl.dsp.window.float({ action = "toggle" }))
for _, dir in ipairs({ "left", "right", "up", "down" }) do
    bind("Windows", "SUPER + " .. dir, "Move focus", hl.dsp.focus({ direction = dir }))
end
for _, dir in ipairs({ "left", "right", "up", "down" }) do
    bind("Windows", "SUPER + SHIFT + " .. dir, "Swap window", hl.dsp.window.swap({ direction = dir }))
end
bind("Windows", "SUPER + mouse:272", "Move window", hl.dsp.window.drag(), { mouse = true })
bind("Windows", "SUPER + mouse:273", "Resize window", hl.dsp.window.resize(), { mouse = true })

-- Which monitor each workspace is on: custom.desk.monitors (monitors.lua).
for i = 1, 10 do
    bind("Workspaces", "SUPER + " .. i % 10, "Go to workspace 1 to 10", hl.dsp.focus({ workspace = i }))
end
for i = 1, 10 do
    bind("Workspaces", "SUPER + SHIFT + " .. i % 10, "Move window to workspace", hl.dsp.window.move({ workspace = i }))
end

if panels.audio then
    bind("Audio and media", "SUPER + SHIFT + O", "Cycle audio output", hl.dsp.exec_cmd("audio-output-cycle"))
end
bind("Audio and media", "XF86AudioRaiseVolume", "Volume up / down",
    hl.dsp.exec_cmd("wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
bind("Audio and media", "XF86AudioLowerVolume", "Volume up / down",
    hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"), { locked = true, repeating = true })
-- The built-in panel's backlight (custom.desk.backlight). -d, because
-- brightnessctl's default device can be an LED.
if host.backlight then
    local brightness = "brightnessctl -d '" .. host.backlight:gsub("'", "'\\''") .. "' set "
    bind("Audio and media", "XF86MonBrightnessUp", "Display brightness up / down",
        hl.dsp.exec_cmd(brightness .. "5%+"), { locked = true, repeating = true })
    bind("Audio and media", "XF86MonBrightnessDown", "Display brightness up / down",
        hl.dsp.exec_cmd(brightness .. "5%-"), { locked = true, repeating = true })
end
bind("Audio and media", "XF86AudioMute", "Mute output / microphone",
    hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
bind("Audio and media", "XF86AudioMicMute", "Mute output / microphone",
    hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true })
bind("Audio and media", "XF86AudioPlay", "Play, next, previous", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
bind("Audio and media", "XF86AudioPause", "Play, next, previous", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
bind("Audio and media", "XF86AudioNext", "Play, next, previous", hl.dsp.exec_cmd("playerctl next"), { locked = true })
bind("Audio and media", "XF86AudioPrev", "Play, next, previous", hl.dsp.exec_cmd("playerctl previous"), { locked = true })
-- maicord's own mute and deafen, through its tray menu, so they reach it
-- unfocused or hidden to the tray. Unlike the media keys, not while
-- locked.
if host.maicord then
    bind("Audio and media", "SUPER + CTRL + M", "maicord mute / deafen", hl.dsp.exec_cmd("desk-maicord mute"))
    bind("Audio and media", "SUPER + CTRL + D", "maicord mute / deafen", hl.dsp.exec_cmd("desk-maicord deafen"))
end

local slurped = "g=$(slurp) && "
local notifySaved = "busctl --user --quiet call org.freedesktop.Notifications /org/freedesktop/Notifications"
    .. " org.freedesktop.Notifications Notify 'susssasa{sv}i' Screenshot 0 '' Screenshot 'Saved and copied' 0 0 3000"
local function saveAndCopy(grimArgs)
    return "f=\"$HOME/Pictures/Screenshots/Screenshot from $(date '+%Y-%m-%d %H-%M-%S').png\" && grim " .. grimArgs
        .. " \"$f\" && wl-copy --type image/png < \"$f\" && " .. notifySaved
end
-- In Satty, Enter, Ctrl+C and the copy button copy, save and close; Ctrl+S
-- only saves and keeps it open.
local satty = "satty --filename - --output-filename '~/Pictures/Screenshots/Screenshot from %Y-%m-%d %H-%M-%S.png'"
    .. " --copy-command wl-copy --save-after-copy --early-exit copy --actions-on-enter save-to-clipboard"
-- Each on its Print key, and on Super+Ctrl+<digit> as well where the host has
-- no Print key (host.screenshotKeys); one description, so one row on the
-- cheat sheet. hl.bind keeps its own reference to the dispatcher's function,
-- so both keys can share it.
local function screenshot(keys, digit, description, dispatcher)
    bind("Capture and dictation", keys, description, dispatcher)
    if host.screenshotKeys then
        bind("Capture and dictation", "SUPER + CTRL + " .. digit, description, dispatcher)
    end
end
screenshot("Print", 4, "Screenshot region", hl.dsp.exec_cmd(slurped .. saveAndCopy("-g \"$g\"")))
screenshot("SHIFT + Print", 3, "Screenshot monitor", function()
    hl.dispatch(hl.dsp.exec_cmd(saveAndCopy("-o " .. hl.get_active_monitor().name)))
end)
screenshot("SUPER + Print", 5, "Edit region in Satty", hl.dsp.exec_cmd(slurped .. "grim -g \"$g\" - | " .. satty))
screenshot("SUPER + SHIFT + Print", 6, "Edit monitor in Satty", function()
    hl.dispatch(hl.dsp.exec_cmd("grim -o " .. hl.get_active_monitor().name .. " - | " .. satty))
end)
-- Hyprland gives the portal shortcuts Hex registers no key, so these run
-- Hex's commands instead. Dictation records while the chord is held: the
-- release bind matches the modifiers held at press, so letting go of Ctrl or
-- Alt before Space still stops it.
bind("Capture and dictation", "CTRL + ALT + SPACE", "Dictate (hold)", hl.dsp.exec_cmd("hex dictation start"))
bind("Capture and dictation", "CTRL + ALT + SPACE", "Dictate (hold)", hl.dsp.exec_cmd("hex dictation stop"),
    { release = true })
bind("Capture and dictation", "CTRL + ALT + V", "Paste last dictation", hl.dsp.exec_cmd("hex paste-last"))

bind("Notifications", "SUPER + COMMA", "Dismiss newest", hl.dsp.exec_cmd("qs ipc call notifications dismissNewest"))
bind("Notifications", "SUPER + SHIFT + COMMA", "Dismiss all", hl.dsp.exec_cmd("qs ipc call notifications dismissAll"))
-- Critical notifications still show.
bind("Notifications", "SUPER + CTRL + COMMA", "Do not disturb", hl.dsp.exec_cmd("qs ipc call notifications toggleDnd"))

if host.gaming then
    -- DP-2 off, no animations or blur; again to undo. Turning it off reloads the
    -- config, which brings back DP-2, animations and blur from the other files
    -- and resets this flag with the rest of Lua state.
    local gameMode = false
    bind("Session", "SUPER + CTRL + G", "Game mode", function()
        if gameMode then
            hl.dispatch(hl.dsp.reload_config())
            return
        end
        gameMode = true
        hl.monitor({ output = "DP-2", disabled = true })
        hl.config({ animations = { enabled = false }, decoration = { blur = { enabled = false } } })
    end)
end
bind("Session", "SUPER + K", "Keybindings", hl.dsp.exec_cmd("qs ipc call cheatsheet toggle"))
bind("Session", "SUPER + ESCAPE", "Session menu", hl.dsp.exec_cmd("qs ipc call session toggle"))
bind("Session", "SUPER + L", "Lock", hl.dsp.exec_cmd(require("lock")))
bind("Session", "SUPER + N", "Network", hl.dsp.exec_cmd("qs ipc call network toggle"))
if panels.audio then
    bind("Session", "SUPER + A", "Audio", hl.dsp.exec_cmd("qs ipc call audio toggle"))
end
if panels.calendar then
    bind("Session", "SUPER + C", "Calendar", hl.dsp.exec_cmd("qs ipc call calendar toggle"))
    bind("Session", "SUPER + SHIFT + C", "Calendar, full screen", hl.dsp.exec_cmd("qs ipc call calendarfull toggle"))
end
if panels.system then
    bind("Session", "SUPER + Y", "System", hl.dsp.exec_cmd("qs ipc call system toggle"))
end
if host.power then
    bind("Session", "SUPER + P", "Power", hl.dsp.exec_cmd("qs ipc call power toggle"))
end
bind("Session", "SUPER + B", "Bluetooth", hl.dsp.exec_cmd("qs ipc call bluetooth toggle"))
if panels.office then
    bind("Session", "SUPER + O", "Office", hl.dsp.exec_cmd("qs ipc call office toggle"))
end
-- Super+F is Fullscreen.
bind("Session", "SUPER + G", "Fleet", hl.dsp.exec_cmd("qs ipc call fleet toggle"))
bind("Session", "SUPER + V", "Tailscale", hl.dsp.exec_cmd("qs ipc call tailscale toggle"))
bind("Session", "SUPER + U", "Tokens", hl.dsp.exec_cmd("qs ipc call tokens toggle"))
if panels.weather then
    bind("Session", "SUPER + H", "Weather", hl.dsp.exec_cmd("qs ipc call weather toggle"))
end
-- Super+Shift+B is Firefox.
bind("Session", "SUPER + CTRL + B", "Bluetooth on/off", hl.dsp.exec_cmd("qs ipc call bluetooth power"))
-- logind must ignore a short press (HandlePowerKey), or it powers off before
-- the menu shows.
if host.powerKeyMenu then
    bind("Session", "XF86PowerOff", "Session menu", hl.dsp.exec_cmd("qs ipc call session toggle"))
end
