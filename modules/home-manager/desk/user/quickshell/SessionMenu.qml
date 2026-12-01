import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.common

// The session menu, on the focused monitor, drawn by common/MenuBox.qml.
// Toggled over IPC:
//   qs ipc call session toggle
// Reboot and Shut down act on a second activation; moving to another row
// disarms them.
Scope {
    id: root

    property bool open: false

    // Glyphs are Font Awesome code points in the Nerd Font.
    readonly property var entries: [
        {
            label: "Lock",
            glyph: "",
            key: "L",
            enabled: true,
            command: LockState.command
        },
        {
            label: "Log out",
            glyph: "",
            key: "O",
            enabled: true,
            // As the rescue bind: UWSM stops the session's units in order.
            command: ["uwsm", "stop"]
        },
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

    IpcHandler {
        target: "session"

        function toggle(): void {
            if (!root.open) {
                Dropdowns.closeOthers("");
                const name = Hyprland.focusedMonitor?.name;
                window.screen = Array.from(Quickshell.screens).find(s => s.name === name) ?? Quickshell.screens[0];
                menu.reset();
            }
            root.open = !root.open;
        }
    }

    PanelWindow {
        id: window

        visible: root.open
        color: Style.scrim
        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        WlrLayershell.namespace: "desk-session"

        onVisibleChanged: if (visible)
            keys.forceActiveFocus()

        // The window is the scrim: a click anywhere off the box closes.
        MouseArea {
            anchors.fill: parent
            onClicked: root.open = false
        }

        Item {
            id: keys

            focus: true
            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape)
                    root.open = false;
                else if (!menu.key(event))
                    return;
                event.accepted = true;
            }
        }

        MenuBox {
            id: menu

            anchors.centerIn: parent
            width: 300
            height: implicitHeight
            title: "SESSION"
            entries: root.entries
            onChosen: entry => {
                console.info("session:", JSON.stringify(entry.command));
                Quickshell.execDetached(entry.command);
                root.open = false;
            }
        }
    }
}
