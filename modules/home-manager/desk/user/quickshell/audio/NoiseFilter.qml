pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire

// The noise filter in front of the default microphone: the NixOS side's
// RNNoise smart filter (custom.desk.audio.noiseFilter), whose capture half
// follows the default source. desk-noise-filter keeps the on/off choice in
// ~/.local/state/desk/mic.json and sets it on the filter. A PipeWire restart
// puts the filter back to its config's value, so the saved choice is applied
// each time the filter's capture node appears, whether the panel is open or
// not; nothing else runs while it is closed.
Singleton {
    id: root

    readonly property PwNode capture: Pipewire.nodes.values.find(n => n.name === "effect_input.rnnoise") ?? null
    // The node programs record from while the filter is in front of the
    // default source, and the one its level is read from.
    readonly property PwNode output: Pipewire.nodes.values.find(n => n.name === "effect_output.rnnoise") ?? null
    readonly property bool present: capture !== null
    // What the filter reported after the last command: true, false, or null
    // (not read yet, or no value).
    property var on: null
    property string pending: ""

    // Switches the filter; the choice is saved even if applying it fails.
    function toggle(): void {
        run(on === false ? "on" : "off");
    }

    // Reads what the filter reports now; the audio panel asks on opening,
    // in case something else switched it.
    function refresh(): void {
        if (present)
            run("status");
    }

    function run(arg: string): void {
        if (helper.running) {
            pending = arg;
            return;
        }
        helper.command = ["desk-noise-filter", arg];
        helper.running = true;
    }

    onCaptureChanged: {
        if (capture)
            run("apply");
        else
            on = null;
    }

    Process {
        id: helper

        stdout: SplitParser {
            onRead: line => {
                let s = null;
                try {
                    s = JSON.parse(line);
                } catch (e) {
                    console.warn("noise filter: unreadable answer:", line);
                    return;
                }
                root.on = s.present ? s.on : null;
            }
        }
        stderr: SplitParser {
            onRead: line => console.warn("desk-noise-filter:", line)
        }
        onRunningChanged: if (!running && root.pending !== "") {
            const next = root.pending;
            root.pending = "";
            root.run(next);
        }
    }

    // desk-noise-filter gives each PipeWire call 5 s; this stops it if it
    // hangs past that anyway.
    Timer {
        running: helper.running
        interval: 15000
        onTriggered: helper.signal(15)
    }
}
