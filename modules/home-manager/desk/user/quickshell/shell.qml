// The desktop shell: one Quickshell process. Each component is a file in
// this directory and one line below, in a loader when it belongs to a panel
// a host can turn off (Host.qml). The installed copy is read-only; a
// switch that changes it reloads the shell through the "shell" target below.
// See modules/home-manager/desk/README.md in nixos-configs.

// Read at startup only, so a change needs a restart. Sets the icon theme
// here rather than leaving it to Qt's platform theme, whose answer depends on
// the environment the service starts with.
//@ pragma IconTheme Adwaita

import Quickshell
import Quickshell.Io
import qs.calendar
import qs.tray

ShellRoot {
    // Called by Home Manager activation (desk-reload) after a switch that
    // changed this tree.
    // The answer is how the caller knows the call ran: `qs ipc call` exits 0
    // even when the shell refused it.
    IpcHandler {
        target: "shell"

        function reload(): string {
            Quickshell.reload(false);
            return "reloaded";
        }
    }

    Launcher {}
    Bar {}
    Notifications {}
    Osd {}
    Cheatsheet {}
    SessionMenu {}
    Polkit {}
    Network {}
    LazyLoader {
        active: Host.shows("Audio")
        Audio {}
    }
    LazyLoader {
        active: Host.shows("Calendar")
        Calendar {}
    }
    LazyLoader {
        active: Host.shows("CalendarFull")
        CalendarFull {}
    }
    LazyLoader {
        active: Host.shows("System")
        System {}
    }
    LazyLoader {
        active: Host.shows("Power")
        Power {}
    }
    BluetoothPanel {}
    LazyLoader {
        active: Host.shows("Office")
        Office {}
    }
    Fleet {}
    Tailscale {}
    Tokens {}
    LazyLoader {
        active: Host.shows("Weather")
        Weather {}
    }
    LazyLoader {
        active: Host.shows("Recording")
        Recording {}
    }
    TrayMenu {}
    LazyLoader {
        active: Host.shows("Reminders")
        Reminders {}
    }
    Lockscreen {}
}
