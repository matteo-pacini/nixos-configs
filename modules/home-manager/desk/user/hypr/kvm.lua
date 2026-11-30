-- Monitors behind a KVM switch (custom.desk.kvm): host.lua's `kvm` lists
-- their output selectors. The KVM does not always drop a monitor's hot-plug
-- signal when it switches away, so DRM keeps the connector connected and
-- Hyprland keeps the monitor on, dark, while the built-in panel (internal.lua)
-- stays off. Its USB hub does come and go, and desk-kvm (systemd user units
-- the hub starts and stops) calls the functions in the global `desk_kvm` over
-- `hyprctl eval`:
-- - away(): the hub is gone; the monitors are turned off by their rules;
-- - back(): the hub is here; they are turned on again;
-- - off(), then on() a moment later: a monitor left dark after back() (or at
--   the session's start) is turned off and on once.
-- A reload drops rules set by eval and runs the config again, so the "away"
-- state is a file in $XDG_RUNTIME_DIR that away() writes and back() removes:
-- setup() turns the monitors off again at every load while it exists. The
-- directory goes when the user's last session ends, and desk-kvm calls
-- back() or away() at each session's start, so a stale file does not last.
-- A monitor DRM connects while the KVM is away can come with no EDID, so with
-- no description (aquamarine reads it only when DRM connects the connector),
-- and no `desc:` rule matches it until DRM connects it again. While away,
-- every such output is also turned off by its connector name.
-- WAIT-FOR manual: none (checked 2026-11-30)
local M = {}

-- The state file, or nil without XDG_RUNTIME_DIR.
function M.statePath()
    local dir = os.getenv("XDG_RUNTIME_DIR")
    return dir and (dir .. "/desk-kvm-away")
end

local function exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function firstLine(path)
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local line = f:read("l")
    f:close()
    return line
end

-- DRM's view of connector `name` (Hyprland's monitor name): its sysfs
-- `status` ("connected", …) and `enabled` ("enabled" while the connector has
-- a CRTC, else "disabled"), or nil if no card has that connector.
function M.drm(name, root)
    root = root or "/sys/class/drm"
    for card = 0, 9 do
        local dir = root .. "/card" .. card .. "-" .. name
        local status = firstLine(dir .. "/status")
        if status then
            return status, firstLine(dir .. "/enabled")
        end
    end
end

-- Whether Hyprland's monitor `m` ({ name, description }) is the one
-- `selector` names: a connector name, or `desc:` and the start of its
-- description (Hyprland's own rule match, Monitor.cpp matchesStaticSelector).
local function matches(selector, m)
    if selector:sub(1, 5) == "desc:" then
        local want = selector:sub(6):match("^%s*(.-)%s*$")
        return (m.description or ""):sub(1, #want) == want
    end
    return m.name == selector
end

-- The names of the outputs in `monitors` (Hyprland's list) with no
-- description, Hyprland's FALLBACK output aside.
function M.nameless(monitors)
    local found = {}
    for _, m in ipairs(monitors) do
        if m.name ~= "FALLBACK" and (m.description or "") == "" then
            found[#found + 1] = m.name
        end
    end
    return found
end

-- The selectors in `outputs` whose monitor is dark: Hyprland lists it, DRM
-- reports its connector connected, and either Hyprland has it off or DRM
-- gives it no CRTC. `monitors` is Hyprland's list ({ name, description,
-- enabled }), `drm(name)` returns status and enabled as M.drm does.
function M.dark(monitors, outputs, drm)
    local found = {}
    for _, selector in ipairs(outputs) do
        for _, m in ipairs(monitors) do
            if matches(selector, m) then
                local status, enabled = drm(m.name)
                if status == "connected" and (not m.enabled or enabled == "disabled") then
                    found[#found + 1] = selector
                end
                break
            end
        end
    end
    return found
end

-- Called by monitors.lua after the host's monitor rules. `outputs` is
-- host.lua's `kvm`; `opts.state` and `opts.drm` replace the state file and
-- the DRM reader (for the tests).
function M.setup(outputs, opts)
    opts = opts or {}
    local state = opts.state or M.statePath()
    local drm = opts.drm or M.drm
    -- What off() turned off, for on().
    local toggled = {}
    -- The outputs turned off by connector name, for back().
    local blind = {}

    local function set(list, disabled)
        for _, output in ipairs(list) do
            hl.monitor({ output = output, disabled = disabled })
        end
    end
    -- Hyprland applies a monitor rule at a monitor's next frame; a
    -- notification schedules one on every monitor (NotificationOverlay.cpp),
    -- which an idle desktop would not render for a while.
    local function notify(text)
        hl.notification.create({ text = text, duration = 2000 })
    end
    local function away()
        return state ~= nil and exists(state)
    end
    local function hide(names)
        for _, name in ipairs(names) do
            local listed = false
            for _, b in ipairs(blind) do
                listed = listed or b == name
            end
            if not listed then
                hl.monitor({ output = name, disabled = true })
                blind[#blind + 1] = name
            end
        end
    end

    if away() then
        set(outputs, true)
        hide(M.nameless(hl.get_monitors({ all = true })))
    end
    -- At a session's start the outputs come after the config has run.
    hl.on("monitor.added", function(monitor)
        if away() then
            hide(M.nameless({ monitor }))
        end
    end)

    desk_kvm = {
        away = function()
            toggled = {}
            if state then
                local f = io.open(state, "w")
                if f then
                    f:close()
                end
            end
            set(outputs, true)
            hide(M.nameless(hl.get_monitors({ all = true })))
            notify("KVM away: external monitors off")
        end,
        back = function()
            if state then
                os.remove(state)
            end
            -- Before the `desc:` rules: the last rule that matches an output
            -- wins, and an output DRM has connected again since has its
            -- description and the same connector name.
            set(blind, false)
            blind = {}
            set(outputs, false)
            notify("KVM back: external monitors on")
        end,
        off = function()
            if away() then
                toggled = {}
                return
            end
            toggled = M.dark(hl.get_monitors({ all = true }), outputs, drm)
            if #toggled > 0 then
                set(toggled, true)
                notify("Turning a dark external monitor off and on")
            end
        end,
        -- After away() this has nothing to turn on: away() empties the list.
        on = function()
            if #toggled > 0 then
                set(toggled, false)
                notify("External monitor on again")
            end
            toggled = {}
        end,
    }
end

return M
