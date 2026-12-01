pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import "power.js" as P

// What Bar.qml and Power.qml share: where the panel is open, and the battery
// and presets as power.js keeps them from `desk-power` (desk-power.py in
// nixos-configs describes the protocol).
//
// On a host with the power panel (Host.qml) the helper runs for as long as
// the shell does, since the bar shows the battery, and is started again if
// it exits. It only waits on the system bus between changes.
//
// With Host.lidLock, unplugging the AC while the lid is closed starts the
// lock screen; hypr/internal.lua locks a lid closed on battery.
Singleton {
    id: root

    // Name of the monitor the panel is open on, or "" while it is closed.
    property string screen: ""
    readonly property bool open: screen !== ""

    // power.js's state, and the host's low and critical limits.
    property var st: P.initial()
    readonly property var limits: Host.power ?? ({})

    // The built-in panel's rate while Efficient runs on battery, or 0.
    readonly property int efficientRefresh: Host.power?.efficientRefresh ?? 0

    // The helper sends the battery driver's own percent too.
    readonly property bool sysfsCapacity: Host.power?.sysfsCapacity === true

    // The current helper process has started.
    property bool started: false

    // Asks Power.qml to open the panel on `screen`, or close it.
    signal toggleRequested(string screen)

    // Writes one command line to the helper; dropped while it is not running.
    function send(cmd: string): void {
        if (!proc.running)
            return;
        st = P.sent(st);
        console.info("power helper: send", cmd);
        proc.write(cmd + "\n");
    }

    // A key name from power.js's key() pressed (or clicked) in the open
    // panel. Returns the effect's kind for Power.qml, which performs "close".
    function key(name: string, repeat: bool): string {
        const e = P.key(st, limits, name, repeat);
        if (e.kind === "send")
            send(e.cmd);
        return e.kind;
    }

    function handle(line: string): void {
        let ev;
        try {
            ev = JSON.parse(line);
        } catch (e) {
            console.warn("power helper:", line);
            return;
        }
        const before = st.snap;
        st = P.apply(st, ev);
        if (Host.lidLock && !LockState.held && P.unplugged(before, st.snap))
            lid.running = true;
        if (P.healthy(ev))
            restart.interval = 2000;
        if (ev && ev.event === "error")
            console.warn("power helper: refused", ev.cmd, ev.message);
        else if (ev && ev.ok === false)
            console.warn("power helper:", ev.error);
    }

    Process {
        id: proc

        command: ["desk-power"].concat(root.efficientRefresh > 0 && Host.internalOutput !== "" ? ["--efficient-refresh", String(root.efficientRefresh), "--internal", Host.internalOutput] : [], root.sysfsCapacity ? ["--sysfs-capacity"] : [])
        // Never on a host without the power panel (Host.qml).
        running: Host.power !== null
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.handle(line)
        }
        stderr: SplitParser {
            onRead: line => console.warn("power helper:", line)
        }
        onStarted: {
            root.started = true;
            if (root.st.helper !== "running") {
                root.st = P.initial();
                console.info("power helper: running again");
            }
        }
        onExited: code => console.warn("power helper exited with", code)
        // Without `started` first, the binary could not be run.
        onRunningChanged: {
            if (running || Host.power === null)
                return;
            root.st = P.helperLost(root.st, root.started ? "stopped" : "missing");
            root.started = false;
            restart.start();
        }
    }

    // logind's LidClosed, read once per unplug: the shell gets no lid events.
    Process {
        id: lid

        command: ["busctl", "--timeout=2", "get-property", "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "LidClosed"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (P.lidClosed(text) && !LockState.held)
                    LockState.lock();
            }
        }
    }

    // 2 s, doubling up to a minute while it keeps failing; back to 2 s once
    // the helper has sent a reading.
    Timer {
        id: restart

        interval: 2000
        onTriggered: {
            proc.running = true;
            interval = Math.min(interval * 2, 60000);
        }
    }
}
