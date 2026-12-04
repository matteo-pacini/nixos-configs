pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire

// The noise filter, on at most one microphone: the NixOS side's
// desk-noise-filter.service (custom.desk.audio.noiseFilter), a filter process
// that runs only while the state file in $XDG_RUNTIME_DIR names a microphone
// and reads that file at every start, so a PipeWire restart needs nothing
// from here. desk-noise-filter writes the file and starts, restarts or stops
// the unit; this runs it for N and once each time the audio panel opens, and
// at no other time.
Singleton {
    id: root

    // The filter's source, the node programs on its microphone record from.
    readonly property PwNode output: Pipewire.nodes.values.find(n => n.name === "effect_output.noise-filter") ?? null
    // The node.name of the microphone the running filter is on, or null when
    // none runs. Quickshell fills a node's properties only once it is bound:
    // the audio panel binds every source while it is open.
    readonly property var target: output?.properties["desk.noise-filter.target"] ?? null
    // The unit exists on this host, as the last answer from
    // desk-noise-filter said; N is offered only then.
    property bool installed: false
    property var pending: null

    // N on a microphone: off if the filter is on it, otherwise onto it.
    function toggle(name: string): void {
        run(["toggle", name]);
    }

    function refresh(): void {
        run(["status"]);
    }

    function run(args: var): void {
        if (helper.running) {
            pending = args;
            return;
        }
        helper.command = ["desk-noise-filter"].concat(args);
        helper.running = true;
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
                root.installed = s.installed === true;
            }
        }
        stderr: SplitParser {
            onRead: line => console.warn("desk-noise-filter:", line)
        }
        onRunningChanged: if (!running && root.pending !== null) {
            const next = root.pending;
            root.pending = null;
            root.run(next);
        }
    }

    // desk-noise-filter gives pw-dump 5 s and systemctl 10 s; this stops it
    // if it hangs past that anyway.
    Timer {
        running: helper.running
        interval: 20000
        onTriggered: helper.signal(15)
    }
}
