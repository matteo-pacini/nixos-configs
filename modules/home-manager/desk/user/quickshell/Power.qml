import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.common
import qs.power
import "power/power.js" as P

// The power panel, hanging under the bar's battery item on one monitor.
// Toggled over IPC (on the focused monitor) or from the bar:
//   qs ipc call power toggle
// The battery and its estimate, the preset used on battery (1 2 3), and the
// one-shot charge past the limit (F). power.js decides everything drawn and
// what each key does; this file draws its view and passes keys on.
Scope {
    id: root

    readonly property bool open: PowerShared.open
    readonly property int panelWidth: 420

    // Views as JSON strings first: a string property notifies only when it
    // changes, so a snapshot that changes nothing shown rebuilds nothing.
    readonly property string viewJson: open ? JSON.stringify(P.view(PowerShared.st, PowerShared.limits)) : ""
    readonly property var v: viewJson !== "" ? JSON.parse(viewJson) : null
    readonly property string hintsJson: open ? JSON.stringify(P.hints(PowerShared.st, PowerShared.limits)) : "[]"
    readonly property var hints: JSON.parse(hintsJson)
    readonly property bool shown: v !== null && v.single === ""

    // power.js's tone names.
    function tone(name: string): color {
        switch (name) {
        case "soft":
            return Style.soft;
        case "dim":
            return Theme.comment;
        case "orange":
            return Theme.orange;
        case "red":
            return Theme.red;
        case "green":
            return Theme.green;
        case "cyan":
            return Theme.cyan;
        default:
            return Theme.foreground;
        }
    }

    function alpha(c: color, a: real): color {
        return Qt.rgba(c.r, c.g, c.b, a);
    }

    function toggle(screen: string): void {
        if (open) {
            close();
            return;
        }
        Dropdowns.closeOthers("power");
        window.screen = Array.from(Quickshell.screens).find(s => s.name === screen) ?? Quickshell.screens[0];
        PowerShared.screen = window.screen.name;
    }

    function close(): void {
        PowerShared.screen = "";
    }

    function act(name: string, repeat: bool): void {
        if (PowerShared.key(name, repeat) === "close")
            close();
    }

    // Returns true when the key was used.
    function key(event: var): bool {
        const plain = (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier;
        const keys = {
            [Qt.Key_1]: "1",
            [Qt.Key_2]: "2",
            [Qt.Key_3]: "3",
            [Qt.Key_F]: "F"
        };
        const name = event.key === Qt.Key_Escape ? "Esc" : plain ? keys[event.key] : undefined;
        if (name === undefined)
            return false;
        act(name, event.isAutoRepeat);
        return true;
    }

    Component.onCompleted: Dropdowns.add("power", PowerShared)

    Connections {
        target: PowerShared

        function onToggleRequested(screen) {
            root.toggle(screen);
        }
    }

    IpcHandler {
        target: "power"

        function toggle(): void {
            root.toggle(Hyprland.focusedMonitor?.name ?? "");
        }
    }

    PanelWindow {
        id: window

        visible: root.open
        color: "transparent"
        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        WlrLayershell.namespace: "desk-power"
        onVisibleChanged: if (visible)
            keys.forceActiveFocus()

        // A click off the panel closes it, the bar's item included.
        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }

        Item {
            id: keys

            focus: true
            Keys.onPressed: event => {
                if (root.key(event))
                    event.accepted = true;
            }
        }

        DropCard {
            centre: root.open ? Dropdowns.centre("power", PowerShared.screen) : -1
            cardWidth: root.panelWidth
            contentHeight: content.implicitHeight

            Column {
                id: content

                x: 1
                y: 1
                width: parent.width - 2

                // The helper's state or error, alone.
                Text {
                    visible: root.v !== null && root.v.single !== ""
                    width: parent.width
                    padding: 14
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: root.v ? root.v.single : ""
                    color: Style.soft
                    font.family: Theme.fontUi
                    font.pixelSize: 13
                }

                // The battery, its percent and what it is doing.
                Row {
                    visible: root.shown
                    x: 14
                    width: parent.width - 28
                    topPadding: 14
                    bottomPadding: 6
                    spacing: 14

                    Battery {
                        anchors.verticalCenter: parent.verticalCenter
                        size: 2
                        fill: root.shown ? root.v.fill : 0
                        fillColor: root.tone(root.shown ? root.v.fillTone : "dim")
                        tick: root.shown ? root.v.tick : -1
                        tickDashed: root.shown && root.v.tickDashed
                        bolt: root.shown && root.v.bolt
                    }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 56 - 14
                        spacing: 4

                        Text {
                            text: root.shown ? root.v.percent : ""
                            color: Theme.foreground
                            font.family: Theme.fontMono
                            font.pixelSize: 30
                            font.weight: Font.DemiBold
                        }

                        Text {
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: root.shown ? root.v.status : ""
                            color: Style.soft
                            font.family: Theme.fontUi
                            font.pixelSize: 13
                        }
                    }
                }

                // The preset used on battery; greyed on AC, the choice ringed.
                Column {
                    id: presets

                    readonly property var picker: root.shown ? root.v.picker : null

                    visible: root.shown
                    width: parent.width

                    SectionHeader {
                        text: "PRESET ON BATTERY"
                    }

                    Text {
                        visible: presets.picker === null
                        x: 14
                        width: parent.width - 28
                        bottomPadding: 10
                        wrapMode: Text.Wrap
                        text: "No power profiles service on the system bus, so no presets."
                        color: Style.soft
                        font.family: Theme.fontUi
                        font.pixelSize: 12
                    }

                    Column {
                        visible: presets.picker !== null
                        x: 14
                        width: parent.width - 28
                        topPadding: 4
                        bottomPadding: 10
                        spacing: 8

                        Rectangle {
                            id: seg

                            readonly property var picker: presets.picker
                            readonly property var segments: picker ? picker.segments : []

                            width: parent.width
                            height: 28
                            radius: 7
                            color: "transparent"
                            border.width: 1
                            border.color: Theme.currentLine
                            clip: true

                            Row {
                                anchors.fill: parent
                                anchors.margins: 1

                                Repeater {
                                    model: seg.segments

                                    Rectangle {
                                        id: segment

                                        required property var modelData
                                        required property int index
                                        readonly property bool chosen: modelData.active
                                        readonly property bool live: seg.picker !== null && seg.picker.enabled

                                        width: parent.width / seg.segments.length
                                        height: parent.height
                                        radius: 6
                                        color: chosen && live ? Theme.purple : segArea.containsMouse && live ? Theme.currentLine : "transparent"
                                        border.width: chosen && !live ? 1 : 0
                                        border.color: Theme.comment

                                        Rectangle {
                                            visible: segment.index > 0
                                            width: 1
                                            height: parent.height
                                            color: Theme.currentLine
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: segment.modelData.label
                                            color: !segment.live ? (segment.chosen ? Style.soft : Theme.comment) : segment.chosen ? "#191a21" : Style.soft
                                            font.family: Theme.fontUi
                                            font.pixelSize: 13
                                            font.weight: segment.chosen && segment.live ? Font.DemiBold : Font.Normal
                                        }

                                        MouseArea {
                                            id: segArea

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: root.act(segment.modelData.key, false)
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            visible: seg.picker !== null && seg.picker.strip !== ""
                            width: parent.width
                            height: stripText.implicitHeight + 12
                            radius: 6
                            color: root.alpha(Theme.comment, 0.16)

                            Text {
                                id: stripText

                                x: 10
                                y: 6
                                width: parent.width - 20
                                wrapMode: Text.Wrap
                                text: seg.picker ? seg.picker.strip : ""
                                color: Style.soft
                                font.family: Theme.fontUi
                                font.pixelSize: 12
                            }
                        }
                    }
                }

                // The charge limit and the one-shot charge to 100%.
                Column {
                    id: chargeSection

                    readonly property var charge: root.shown ? root.v.charge : null

                    visible: root.shown
                    width: parent.width

                    SectionHeader {
                        text: "CHARGE"
                    }

                    Column {
                        x: 14
                        width: parent.width - 28
                        topPadding: 4
                        bottomPadding: 10
                        spacing: 8

                        Text {
                            visible: chargeSection.charge === null
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: "This battery has no charge limit."
                            color: Style.soft
                            font.family: Theme.fontUi
                            font.pixelSize: 12
                        }

                        // The meter: the charge, the top-up's part past the
                        // limit, and the limit's tick.
                        Item {
                            id: meter

                            readonly property var m: chargeSection.charge ? chargeSection.charge.meter : null

                            visible: m !== null
                            width: parent.width
                            height: 8 + 4 + 14

                            Rectangle {
                                width: parent.width
                                height: 8
                                radius: 4
                                color: Style.track
                            }

                            Rectangle {
                                width: meter.m ? parent.width * meter.m.fill : 0
                                height: 8
                                radius: 4
                                color: root.tone(meter.m ? meter.m.fillTone : "dim")
                            }

                            Rectangle {
                                visible: meter.m !== null && meter.m.from >= 0
                                x: meter.m ? parent.width * meter.m.from : 0
                                width: meter.m ? parent.width * (meter.m.fill - meter.m.from) : 0
                                height: 8
                                radius: 4
                                color: Theme.cyan
                            }

                            Rectangle {
                                x: meter.m ? Math.round(parent.width * meter.m.tick) - 1 : 0
                                y: -3
                                width: 2
                                height: 14
                                color: Theme.comment
                            }

                            Text {
                                y: 12
                                text: "0"
                                color: Theme.comment
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                            }

                            Text {
                                y: 12
                                x: meter.m ? Math.round(parent.width * meter.m.tick - width / 2) : 0
                                text: meter.m ? `limit ${Math.round(meter.m.tick * 100)}` : ""
                                color: Theme.comment
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                            }

                            Text {
                                y: 12
                                anchors.right: parent.right
                                text: "100"
                                color: Theme.comment
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                            }
                        }

                        // limit, cycles, health.
                        Grid {
                            readonly property var charge: chargeSection.charge
                            readonly property var pairs: (charge ? [["limit", charge.limit]] : []).concat(root.shown ? root.v.stats : [])

                            visible: pairs.length > 0
                            columns: 2
                            columnSpacing: 10
                            rowSpacing: 1

                            Repeater {
                                model: parent.pairs.flat()

                                Text {
                                    required property var modelData
                                    required property int index

                                    text: modelData
                                    color: index % 2 === 0 ? Theme.comment : Style.soft
                                    font.family: Theme.fontMono
                                    font.pixelSize: 11
                                }
                            }
                        }

                        Rectangle {
                            readonly property var strip: chargeSection.charge ? chargeSection.charge.strip : null

                            visible: strip !== null
                            width: parent.width
                            height: chargeStrip.implicitHeight + 12
                            radius: 6
                            color: root.alpha(strip ? root.tone(strip.tone) : Theme.comment, strip && strip.tone === "soft" ? 0.16 : 0.12)

                            Text {
                                id: chargeStrip

                                x: 10
                                y: 6
                                width: parent.width - 20
                                wrapMode: Text.Wrap
                                text: parent.strip ? parent.strip.text : ""
                                color: parent.strip ? root.tone(parent.strip.tone) : Style.soft
                                font.family: Theme.fontUi
                                font.pixelSize: 12
                            }
                        }

                        Rectangle {
                            id: button

                            readonly property var b: chargeSection.charge ? chargeSection.charge.button : null

                            visible: b !== null
                            width: buttonRow.implicitWidth + 24
                            height: 28
                            radius: 7
                            color: buttonArea.containsMouse && b && b.enabled ? Theme.currentLine : "transparent"
                            border.width: 1
                            border.color: Theme.currentLine

                            Row {
                                id: buttonRow

                                anchors.centerIn: parent
                                spacing: 8

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: button.b ? button.b.label : ""
                                    color: button.b && button.b.enabled ? Theme.foreground : Theme.comment
                                    font.family: Theme.fontUi
                                    font.pixelSize: 13
                                }

                                Text {
                                    visible: button.b !== null && button.b.key !== ""
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: button.b ? button.b.key : ""
                                    color: Theme.cyan
                                    font.family: Theme.fontMono
                                    font.pixelSize: 11
                                }
                            }

                            MouseArea {
                                id: buttonArea

                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: root.act("F", false)
                            }
                        }

                        // The last command the helper could not carry out.
                        Text {
                            visible: text !== ""
                            width: parent.width
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            text: root.shown ? root.v.refused : ""
                            color: Theme.orange
                            font.family: Theme.fontMono
                            font.pixelSize: 11
                        }
                    }
                }

                KeyHints {
                    keys: root.hints
                }
            }
        }
    }
}
