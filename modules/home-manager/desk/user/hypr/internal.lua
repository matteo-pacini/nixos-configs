-- The built-in panel (custom.desk.internalOutput): on while no other monitor
-- is on, off while at least one is. monitors.lua calls follow() after the
-- host's monitor rules, so the panel's own rule (mode, position, cm) is in
-- place and only its `disabled` key changes here. Hyprland moves the
-- workspaces itself: a monitor turned off hands its workspaces to the first
-- monitor left (or, with none, to the next one connected), and a monitor
-- connected takes back the workspaces its rules bind to it.
local M = {}

-- Hyprland's stand-in output while no real monitor is on (src/state/FallbackState.hpp).
local FALLBACK = "FALLBACK"

-- Whether the internal panel should be on: no monitor other than `internal`
-- is enabled. `monitors` is a list of { name, enabled } (Hyprland's monitor
-- objects, or plain tables). A monitor being removed is still listed while
-- monitor.removed runs, but already off.
function M.wanted(monitors, internal)
    for _, m in ipairs(monitors) do
        if m.name ~= internal and m.name ~= FALLBACK and m.enabled then
            return false
        end
    end
    return true
end

-- Sets the panel's rule from the monitors there are now, and again on every
-- monitor added or removed. Hyprland drops these handlers at a reload, which
-- runs the config, and so this, again.
function M.follow(internal)
    local on = nil
    local function sync()
        local want = M.wanted(hl.get_monitors({ all = true }), internal)
        -- Only on a change: turning the panel off or on is itself a monitor
        -- removed or added.
        if want ~= on then
            on = want
            hl.monitor({ output = internal, disabled = not want })
        end
    end
    sync()
    hl.on("monitor.added", sync)
    hl.on("monitor.removed", sync)
end

return M
