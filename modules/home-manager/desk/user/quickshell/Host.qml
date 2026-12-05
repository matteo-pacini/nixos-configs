pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// This host's part of the shell, from ~/.local/share/desk/host.json, which
// Home Manager generates from custom.desk (README.md, "Per-host data"). Read
// once, when first used; a switch that changes the file reloads the shell. A
// missing or unparsable file, or a missing key, gives the value below: every
// optional panel off, no workspace bound to a monitor.
Singleton {
    id: root

    // A binding on text(), not a value set in onLoaded: with blockLoading the
    // first read waits for the file, so nothing that reads Host at startup
    // sees {} first (a Process started from a half-updated Host ran with an
    // empty argument and was never restarted).
    readonly property var file: parse(view.text())

    // The optional panels this host runs, by name: audio, calendar, office,
    // recording, system, weather. Every other component is always on.
    readonly property var panels: file.panels ?? ({})
    // Each monitor's own workspaces, by its match in custom.desk.monitors: a
    // connector name or "desc:" and the start of its description.
    readonly property var workspaceMonitors: file.workspaceMonitors ?? ({})
    // The built-in panel's connector, "" on a host without one.
    readonly property string internalOutput: file.internalOutput ?? ""
    // The built-in panel's backlight, its name under /sys/class/backlight;
    // "" on a host without one.
    readonly property string backlight: file.backlight ?? ""
    // The weather helper's config file (an agenix secret's path).
    readonly property string weatherConfig: file.weatherConfig ?? ""
    // The hardware the system panel reads (custom.desk.system; read by
    // system/profile.js): {} without one, which reads only /proc.
    readonly property var system: file.system ?? ({})
    // The power panel and battery item (custom.desk.power): { low, critical,
    // efficientRefresh, sysfsCapacity (only when true) }, or null on a host
    // without them.
    readonly property var power: file.power ?? null
    // Unplugging the AC with the lid closed locks (custom.desk.lidLock).
    readonly property bool lidLock: file.lidLock === true
    // The folder saved replays go to (custom.desk.recording.directory), ""
    // on a host without the recording panel.
    readonly property string recordingDirectory: file.recording?.directory ?? ""

    // shell.qml's components that belong to an optional panel.
    readonly property var componentPanels: ({
            Audio: "audio",
            Calendar: "calendar",
            CalendarFull: "calendar",
            Reminders: "calendar",
            System: "system",
            Office: "office",
            Recording: "recording",
            Weather: "weather"
        })

    // Whether shell.qml's component `name` runs on this host.
    function shows(name: string): bool {
        if (name === "Power")
            return power !== null;
        const panel = componentPanels[name];
        return panel === undefined || panels[panel] === true;
    }

    // "" (unreadable, warned by the FileView) or bad JSON gives {}.
    function parse(text: string): var {
        if (text === "")
            return {};
        try {
            const parsed = JSON.parse(text);
            return parsed !== null && typeof parsed === "object" ? parsed : {};
        } catch (e) {
            console.warn("host.json:", e.message);
            return {};
        }
    }

    FileView {
        id: view

        path: (Quickshell.env("XDG_DATA_HOME") || Quickshell.env("HOME") + "/.local/share") + "/desk/host.json"
        printErrors: false
        blockLoading: true
        onLoadFailed: console.warn("host.json: not readable; optional panels off")
    }
}
