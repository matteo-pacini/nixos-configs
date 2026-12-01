-- The built-in panel (custom.desk.internalOutput): on while no other monitor
-- is on, off while at least one is, and off while the lid is closed (with
-- custom.desk.lidSwitch), even with no other monitor on: Hyprland then runs
-- on its FALLBACK output. monitors.lua calls follow() after the
-- host's monitor rules, so the panel's own rule (mode, position, cm) is in
-- place and only its `disabled` key changes here. Hyprland moves the
-- workspaces itself: a monitor turned off hands its workspaces to the first
-- monitor left (or, with none, to the next one connected), and a monitor
-- connected takes back the workspaces its rules bind to it. Which workspace
-- the panel shows when it takes over (land()) and when it hands back (sync())
-- is set here. With custom.desk.lidLock, a lid closed on battery also starts
-- the lock screen.
local M = {}

local LOCK = require("lock")

-- Hyprland's stand-in output while no real monitor is on (src/state/FallbackState.hpp).
local FALLBACK = "FALLBACK"

-- The workspaces the bindings reach (bindings.lua, SUPER + 1 to 0).
local FIRST, LAST = 1, 10

-- logind's view of the lid. busctl prints "b true" or "b false".
local LID_COMMAND = "busctl --timeout=2 get-property org.freedesktop.login1 /org/freedesktop/login1 "
    .. "org.freedesktop.login1.Manager LidClosed 2>/dev/null"

-- Whether the internal panel should be on: the lid is not `closed` and no
-- monitor other than `internal` is enabled. `monitors` is a list of { name,
-- enabled } (Hyprland's monitor objects, or plain tables). A monitor being
-- removed is still listed while monitor.removed runs, but already off.
function M.wanted(monitors, internal, closed)
    if closed then
        return false
    end
    for _, m in ipairs(monitors) do
        if m.name ~= internal and m.name ~= FALLBACK and m.enabled then
            return false
        end
    end
    return true
end

-- The panel's monitor object in `monitors`, if it is on.
local function panelOn(monitors, internal)
    for _, m in ipairs(monitors) do
        if m.name == internal and m.enabled then
            return m
        end
    end
end

-- Whether logind reports the lid closed, read through `command` (a shell
-- command printing busctl's answer; default: logind's LidClosed). Anything
-- but "b true", including no answer, is open.
function M.lidClosed(command)
    local p = io.popen(command or LID_COMMAND)
    if not p then
        return false
    end
    local out = p:read("a") or ""
    p:close()
    return out:match("^b true") ~= nil
end

-- Whether the machine runs on battery, by the AC supply's sysfs `online`
-- file at `path`: anything but "1", a missing or unreadable file included, is
-- battery, so that on a fault the lid locks rather than not.
function M.onBattery(path)
    local f = io.open(path, "r")
    if not f then
        return true
    end
    local line = f:read("l")
    f:close()
    return line ~= "1"
end

-- Sets the panel's rule from the monitors there are now, and again on every
-- monitor added or removed, and picks the workspace the panel shows while it
-- takes over. Hyprland drops these handlers and binds at a reload, which runs
-- the config, and so this, again.
-- `lid`: the lid switch's name as Hyprland lists it (`hyprctl devices`), or
-- nil to ignore the lid. Its state is read once here (`opts.lidClosed`, a
-- function, replaces M.lidClosed for the tests), then followed through
-- switch binds.
-- `lidLock`: the AC supply's `online` file, or nil to never lock. With it, a
-- lid closed while M.onBattery (`opts.onBattery`, a function of the path,
-- replaces it for the tests) starts the lock screen; opening the lid never
-- locks or unlocks.
function M.follow(internal, lid, lidLock, opts)
    opts = opts or {}
    local closed = lid ~= nil and (opts.lidClosed or M.lidClosed)()
    local on = nil
    -- The workspace from FIRST to LAST the panel takes over on: the last one
    -- switched to on an external, or the one the panel showed when the lid
    -- closed over it with no external on.
    local last = nil

    local function show(workspace)
        hl.dispatch(hl.dsp.focus({ workspace = workspace }))
    end

    local function sync()
        local monitors = hl.get_monitors({ all = true })
        local want = M.wanted(monitors, internal, closed)
        -- Only on a change: turning the panel off or on is itself a monitor
        -- removed or added.
        if want ~= on then
            on = want
            hl.monitor({ output = internal, disabled = not want })
            -- An external is back. Hyprland has given it its workspaces while
            -- the panel is still on; if the panel showed one of them, it has
            -- plugged the gap with another, often one a rule binds to an
            -- external too, and that rule (applied after this, carrying the
            -- focus) would make the plug that external's active workspace.
            -- Showing a workspace no rule binds first avoids that; it is
            -- emptied, and destroyed, when the panel goes. The focus is still
            -- on the panel here. With no external on (the lid closed), the
            -- workspaces go to FALLBACK and nothing takes one back: the
            -- panel's is kept for when the lid opens.
            local panel = panelOn(monitors, internal)
            local active = panel and panel.active_workspace
            if not want and active and active.id and active.id >= FIRST and active.id <= LAST then
                if M.wanted(monitors, internal) then
                    last = active.id
                else
                    show("name:" .. internal)
                end
            end
        end
    end

    -- When the panel takes over, Hyprland has destroyed the externals' empty
    -- workspaces with them, FALLBACK has opened the lowest-numbered free
    -- workspace no rule binds to another monitor, and the panel, coming on
    -- while FALLBACK still holds that one, the next. FALLBACK leaves last and
    -- hands the panel its workspaces and the focus; this then switches the
    -- panel to `last` (or FIRST), created there if it is gone.
    -- At login the panel, the first monitor, opens that same free workspace
    -- and takes the focus before monitor.added; with no FALLBACK to wait for,
    -- this switches it then. At a docked login the externals arrive after
    -- that, and take FIRST back as on any return (sync()).
    local function land(monitors)
        local panel = panelOn(monitors, internal)
        if not (panel and M.wanted(monitors, internal, closed)) then
            return
        end
        local target = last or FIRST
        local active = panel.active_workspace
        if not (active and active.id == target) then
            show(target)
        end
    end

    sync()
    if lid then
        -- A switch's "on" is libinput's LIBINPUT_SWITCH_STATE_ON, for a lid
        -- closed. locked: also under the lock screen; ignore_mods: whatever
        -- keys are held; dont_inhibit: also while a window inhibits shortcuts.
        -- The lock starts before the panel goes off, but is not waited for:
        -- its client takes the session a moment later, which Hyprland grants
        -- with no output on (SessionLockManager onNewSessionLock). A lock
        -- already held makes systemd-run refuse the second (lock.lua).
        local function follow(state)
            return function()
                if state and lidLock and (opts.onBattery or M.onBattery)(lidLock) then
                    hl.dispatch(hl.dsp.exec_cmd(LOCK))
                end
                closed = state
                sync()
            end
        end
        hl.bind("switch:on:" .. lid, follow(true), { locked = true, ignore_mods = true, dont_inhibit = true })
        hl.bind("switch:off:" .. lid, follow(false), { locked = true, ignore_mods = true, dont_inhibit = true })
    end
    hl.on("monitor.added", sync)
    hl.on("monitor.removed", sync)
    hl.on("monitor.removed", function(monitor)
        if monitor.name == FALLBACK then
            land(hl.get_monitors({ all = true }))
        end
    end)
    -- FALLBACK is listed from its creation until it has left, so while it is
    -- there the panel waits for its leaving above.
    hl.on("monitor.added", function(monitor)
        if monitor.name ~= internal then
            return
        end
        local monitors = hl.get_monitors({ all = true })
        for _, m in ipairs(monitors) do
            if m.name == FALLBACK then
                return
            end
        end
        land(monitors)
    end)
    -- workspace.active fires on a dispatcher's switch (and a gap Hyprland
    -- plugs), not on the workspaces it restores at a hotplug. Not
    -- monitor.focused: a monitor removed moves the focus to the next one
    -- first, so focus cannot tell which external the user was on when both
    -- go at once.
    hl.on("workspace.active", function(workspace)
        local monitor = workspace.monitor
        local id = workspace.id
        if monitor and monitor.name ~= internal and id and id >= FIRST and id <= LAST then
            last = id
        end
    end)
end

return M
