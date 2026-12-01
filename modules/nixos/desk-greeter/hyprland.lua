-- The login screen's Hyprland (desk-greeter, default.nix beside this file).
-- The session's monitor and input files sit beside it, with the desk user's
-- generated host.lua, less lidLock (host-lua.nix), under
-- $XDG_DATA_HOME/desk/hypr (monitors.lua): the same monitors, scales and
-- positions, the built-in panel off while the lid is closed or an external
-- monitor is on (internal.lua, which binds the lid switch), the monitors
-- behind the KVM switch off while it is away (kvm.lua), and the same
-- keyboard layout (input.lua).
--
-- This file's one bind: Ctrl+Alt+BackSpace ends this Hyprland, and
-- desk-greeter then starts the text greeter. It starts only
-- desk-greeter-shell.

require("monitors")
require("input")

hl.config({
    xwayland = { enabled = false },
    animations = { enabled = false },
    misc = {
        disable_hyprland_logo = true,
        force_default_wallpaper = 0,
        background_color = "rgb(000000)",
        disable_autoreload = true,
        disable_watchdog_warning = true,
        disable_hyprland_guiutils_check = true,
    },
    ecosystem = { no_update_news = true, no_donation_nag = true },
})

hl.bind("CTRL + ALT + BackSpace", hl.dsp.exit())

-- Not at top level: the config runs again at every reload.
hl.on("hyprland.start", function()
    local shell = os.getenv("DESK_GREETER_SHELL")
    if shell then
        hl.exec_cmd(shell)
    end
end)
