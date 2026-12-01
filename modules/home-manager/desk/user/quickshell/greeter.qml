import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Greetd
import Quickshell.Wayland
import qs.common
import qs.lock
import "greeter/greeter.js" as G

// The login screen: greetd's greeter, run by desk-greeter
// (modules/nixos/desk-greeter/) in a Hyprland of its own, as the greeter
// user. It draws the lock screen's face (lock/LockFace.qml) on every
// monitor, with the password field on the monitor at the layout's origin,
// asks greetd to log the desk user in, and starts the desk session. Its
// decisions are in greeter/greeter.js.
//
// Its environment, from desk-greeter:
//   GREETD_SOCK           greetd's socket (Quickshell.Services.Greetd)
//   DESK_GREETER_USER     the user it logs in
//   DESK_GREETER_SESSION  the session's command line, as greetd's
//                         initial_session runs it
//   DESK_GREETER_STATUS   a file to write `launched` to once greetd has
//                         taken the session, before exiting; desk-greeter
//                         exits for greetd only after reading it
//   DESK_GREETER_TEST=1   desk-nest only: the IPC functions that type and
//                         press keys, and state()
//
//   qs ipc call greeter ready   "ready" once it has a monitor and greetd;
//                               desk-greeter falls back to the text greeter
//                               if it does not answer so in time
ShellRoot {
    id: root

    // Files are not watched: a reload would throw away what was typed.
    settings.watchFiles: false

    readonly property bool test: Quickshell.env("DESK_GREETER_TEST") === "1"
    readonly property string user: Quickshell.env("DESK_GREETER_USER") ?? ""
    readonly property string session: Quickshell.env("DESK_GREETER_SESSION") ?? ""
    readonly property string statusFile: Quickshell.env("DESK_GREETER_STATUS") ?? ""

    // What LockFace reads.
    readonly property date now: clock.date
    property string buffer: ""
    readonly property int length: buffer.length
    property var st: G.initial()
    readonly property string phase: st.phase
    readonly property string fieldState: G.fieldState(st, buffer.length)
    readonly property var noteLine: G.note(st, capsLock)
    readonly property string note: noteLine.text
    readonly property string noteTone: noteLine.tone
    readonly property string systemMessage: st.message
    readonly property int waiting: 0
    signal replay

    property bool capsLock: false
    property bool menuOpen: false
    readonly property string fieldScreen: G.fieldScreen(Array.from(Quickshell.screens).map(s => ({
                    name: s.name,
                    x: s.x,
                    y: s.y
                })))

    // Glyphs are Font Awesome code points in the Nerd Font, as the session
    // menu's (SessionMenu.qml).
    readonly property var powerEntries: [
        {
            label: "Reboot",
            glyph: "",
            key: "R",
            enabled: true,
            danger: true,
            command: ["systemctl", "reboot"]
        },
        {
            label: "Shut down",
            glyph: "",
            key: "S",
            enabled: true,
            danger: true,
            command: ["systemctl", "poweroff"]
        }
    ]

    // Carries out what a greeter.js function returned.
    function apply(result): void {
        st = result.st;
        switch (result.action) {
        case "create":
            Greetd.createSession(user);
            break;
        case "respond":
            Greetd.respond(buffer);
            buffer = "";
            break;
        case "cancel":
            Greetd.cancelSession();
            break;
        case "restart":
            // greetd answers a cancel with a success, which Quickshell would
            // take as the next session's if that session were already
            // created: the new one waits until that answer is in.
            if (Greetd.state !== GreetdState.Inactive)
                Greetd.cancelSession();
            createLater.restart();
            break;
        case "launch":
            console.info("greeter: starting the session");
            // Not quitting at greetd's answer: `launched` is written first.
            Greetd.launch([session], [], false);
            break;
        }
    }

    function key(event): void {
        const mods = event.modifiers & ~Qt.KeypadModifier;
        event.accepted = true;
        if (menuOpen) {
            if (event.key === Qt.Key_Escape)
                menuOpen = false;
            else
                event.accepted = activeMenu !== null && activeMenu.key(event);
            return;
        }
        if (event.key === Qt.Key_F12) {
            openMenu();
            return;
        }
        if (event.key === Qt.Key_CapsLock) {
            capsDelay.restart();
            return;
        }
        if (phase === "checking" || phase === "launching")
            return;
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (phase === "heldoff")
                apply(G.typed(st));
            else
                apply(G.submit(st, buffer.length));
            return;
        }
        if (event.key === Qt.Key_Escape)
            buffer = "";
        else if (event.key === Qt.Key_Backspace)
            buffer = buffer.slice(0, -1);
        else if (event.text !== "" && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127 && !(mods & Qt.ControlModifier))
            buffer += event.text;
        else {
            event.accepted = false;
            return;
        }
        apply(G.typed(st));
    }

    function openMenu(): void {
        if (activeMenu === null)
            return;
        menuOpen = true;
        activeMenu.reset();
    }

    // The power menu on the field's monitor.
    property MenuBox activeMenu: null

    Component.onCompleted: {
        if (!Greetd.available)
            apply(G.greetdError(st, "GREETD_SOCK is not set"));
        else
            apply(G.begin(st));
        capsCheck.running = true;
    }

    Connections {
        target: Greetd

        function onAuthMessage(message: string, error: bool, responseRequired: bool, echoResponse: bool) {
            root.apply(G.authMessage(root.st, {
                message,
                error,
                responseRequired,
                echoResponse
            }, root.buffer.length));
        }
        function onAuthFailure(message: string) {
            root.buffer = "";
            root.apply(G.authFailure(root.st));
        }
        function onReadyToLaunch() {
            root.apply(G.readyToLaunch(root.st));
        }
        function onLaunched() {
            if (root.statusFile === "")
                Qt.quit();
            else
                writeLaunched.running = true;
        }
        function onError(error: string) {
            console.warn("greeter: greetd:", error);
            root.apply(G.greetdError(root.st, error));
        }
    }

    Process {
        id: writeLaunched

        command: ["sh", "-c", "printf launched >\"$1\"", "sh", root.statusFile]
        onExited: Qt.quit()
    }

    Timer {
        id: createLater

        interval: 300
        onTriggered: root.apply(G.begin(root.st))
    }

    SystemClock {
        id: clock

        precision: SystemClock.Minutes
    }

    Timer {
        id: capsDelay

        // Hyprland updates its keyboard state after passing the key on.
        interval: 80
        onTriggered: capsCheck.running = true
    }

    Process {
        id: capsCheck

        command: ["hyprctl", "devices", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.capsLock = JSON.parse(text).keyboards.some(k => k.main && k.capsLock);
                } catch (e) {
                    console.warn("greeter: cannot read the Caps Lock state:", e.message);
                }
            }
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: window

            required property var modelData
            readonly property bool main: modelData.name === root.fieldScreen

            screen: modelData
            color: "black"
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: main ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            WlrLayershell.namespace: "desk-greeter"

            LockFace {
                id: face

                anchors.fill: parent
                lock: root
                main: window.main
                user: root.user
                checkingLabel: "logging in…"
                corner: "Hyprland"
                hintKey: "F12"
                hintAction: "power"
            }

            // The power menu's scrim: a click off the box closes it.
            Rectangle {
                anchors.fill: parent
                visible: window.main && root.menuOpen
                color: Style.scrim

                MouseArea {
                    anchors.fill: parent
                    onClicked: root.menuOpen = false
                }

                MenuBox {
                    id: menu

                    anchors.centerIn: parent
                    width: 300
                    height: implicitHeight
                    title: "POWER"
                    entries: root.powerEntries
                    onChosen: entry => {
                        console.info("greeter:", JSON.stringify(entry.command));
                        Quickshell.execDetached(entry.command);
                        root.menuOpen = false;
                    }
                }
            }

            Binding {
                when: window.main
                target: root
                property: "activeMenu"
                value: menu
            }
        }
    }

    IpcHandler {
        target: "greeter"

        function ready(): string {
            if (!Greetd.available)
                return "no greetd";
            return Quickshell.screens.length > 0 ? "ready" : "no monitor";
        }

        // desk-nest only, from here on.
        function type(text: string): void {
            if (!root.test)
                return;
            for (const c of text)
                root.key({
                    key: 0,
                    text: c,
                    modifiers: Qt.NoModifier,
                    isAutoRepeat: false,
                    accepted: false
                });
        }
        function press(name: string): void {
            if (!root.test)
                return;
            const keys = {
                enter: Qt.Key_Return,
                escape: Qt.Key_Escape,
                backspace: Qt.Key_Backspace,
                f12: Qt.Key_F12,
                up: Qt.Key_Up,
                down: Qt.Key_Down,
                r: Qt.Key_R,
                s: Qt.Key_S
            };
            if (keys[name] === undefined)
                return;
            root.key({
                key: keys[name],
                text: "",
                modifiers: Qt.NoModifier,
                isAutoRepeat: false,
                accepted: false
            });
        }
        function state(): string {
            if (!root.test)
                return "";
            return JSON.stringify({
                phase: root.st.phase,
                fieldState: root.fieldState,
                failures: root.st.failures,
                note: root.note,
                typed: root.buffer.length,
                menuOpen: root.menuOpen,
                fieldScreen: root.fieldScreen,
                greetd: GreetdState.toString(Greetd.state)
            });
        }
    }
}
