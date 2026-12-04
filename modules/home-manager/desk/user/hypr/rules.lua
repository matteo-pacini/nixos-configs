-- host.gaming (custom.desk.gaming) from the generated host.lua, loaded as in
-- monitors.lua.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if not ok or type(host) ~= "table" then
    host = {}
end

-- Steam games run through Proton have the class steam_app_<id>; Wine and
-- Proton windows on the Wayland driver use the executable's name. The Steam
-- client itself is "steam" and matches neither. Native Linux games keep their
-- own class and are not covered.
if host.gaming then
    hl.window_rule({
        name  = "games",
        match = { class = [[steam_app_\d+|.+\.exe]] },

        fullscreen = true,
        monitor    = "DP-1",
        -- immediate allows tearing; the game content type turns on direct
        -- scanout (looknfeel.lua).
        immediate  = true,
        content    = "game",
        -- The pointer otherwise escapes to DP-2 in fullscreen.
        -- WAIT-FOR closed: https://github.com/hyprwm/Hyprland/discussions/16249
        confine_pointer = true,
    })

    -- Games never scanned out directly. A failed scanout frame sets the
    -- output format again, so the next commit is a modeset; while tearing it
    -- goes out as an async flip, the kernel rejects it every frame, and the
    -- monitor freezes until the game leaves fullscreen. Content type none
    -- keeps these games composited; the rule above still gives them
    -- fullscreen, the monitor, tearing and the confined pointer.
    -- WAIT-FOR closed: https://github.com/hyprwm/aquamarine/issues/489
    -- RE2 patterns, each matched against the whole class.
    local noScanout = {
        [[steam_app_381210]], -- Dead by Daylight
    }
    hl.window_rule({
        name  = "games-no-scanout",
        match = { class = table.concat(noScanout, "|") },

        content = "none",
    })
end

-- Critical notifications (quickshell/Notifications.qml) on the Overlay layer,
-- above fullscreen. Any Overlay surface on a game's monitor stops direct
-- scanout and tearing until it is gone, a fade-out included, so it comes and
-- goes at once.
hl.layer_rule({
    match  = { namespace = "^desk-notifications-critical$" },
    no_anim = true,
})

-- The calendar's big view (quickshell/CalendarFull.qml) blurs its whole
-- monitor. No ignore_alpha (which leaves unblurred every pixel at or below
-- its alpha), so the whole surface is blurred whatever the alpha of the
-- dimming drawn around the card.
hl.layer_rule({
    match = { namespace = "^desk-calendar-full$" },
    blur  = true,
})

-- Exiled Exchange 2's overlay is a transparent XWayland window the size of
-- the game's monitor; blurring behind it blurs the whole game while it shows.
hl.window_rule({
    name  = "ee2-overlay",
    match = { class = "^exiled-exchange-2$" },

    no_blur     = true,
    no_shadow   = true,
    no_dim      = true,
    border_size = 0,
})
