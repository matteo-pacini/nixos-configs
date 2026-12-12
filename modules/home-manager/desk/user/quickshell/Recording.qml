import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs
import qs.common
import qs.recording
import "recording/recording.js" as R

// The recording panel, hanging under the bar's recording item on one
// monitor: the replay buffer's state and why, what it records, the target
// picker (monitors through KMS or the portal, windows through the portal,
// from Hyprland's own lists), and what Nix fixes; E turns to its Settings
// page, which changes desk-replay's settings with `desk-replay set`; O opens
// the clips folder (host.json's) in Files. Toggled from the bar or
// over IPC, and opened on the picker by `desk-replay toggle` when no game
// runs:
//   qs ipc call recording toggle
//   qs ipc call recording pick
// recording.js decides everything drawn and what each key does; this file
// draws its view, runs desk-replay, and reads gsr's memory for the Settings
// page.
Scope {
    id: root

    readonly property bool open: RecordingShared.screen !== ""
    readonly property int panelWidth: 420

    property real now: Date.now() / 1000
    property var ui: R.initialUi()
    property string flash: ""
    property color flashColour: Theme.orange

    // /proc/<gsr's pid>/status and /proc/meminfo as last read; read only
    // while the Settings page shows.
    readonly property bool memoryShown: open && ui.page === "settings"
    readonly property var gsrPid: RecordingShared.replay?.pid ?? null
    property string gsrStatus: ""
    property string meminfo: ""

    // Read only while open: nothing here runs while the panel is closed.
    readonly property var monitors: open ? Hyprland.monitors.values.map(m => ({
                name: m.name,
                width: m.width,
                height: m.height,
                refresh: m.lastIpcObject.refreshRate ?? 0,
                disabled: m.lastIpcObject.disabled === true
            })) : []
    readonly property var windows: open ? Hyprland.toplevels.values.map(t => R.windowOf(t.lastIpcObject, {
                address: t.address !== "" && t.address !== "0" ? "0x" + t.address : "",
                title: t.title,
                monitor: t.monitor?.name ?? "",
                appId: t.wayland?.appId ?? ""
            })) : []

    readonly property var v: R.view({
        replay: RecordingShared.replay,
        last: RecordingShared.lastReplay,
        gamemode: RecordingShared.gamemode,
        monitors,
        windows,
        locked: locked.present ? locked.entries : null,
        directory: Host.recordingDirectory,
        memory: {
            rss: R.procBytes(gsrStatus, "VmRSS"),
            available: R.procBytes(meminfo, "MemAvailable")
        },
        now
    }, ui)

    // A selection falls back when its row goes; keep the fallback. Later,
    // not inside the change: ui is one of v's inputs.
    onVChanged: Qt.callLater(keepSelection)

    function keepSelection(): void {
        if (ui.selected !== v.selected || ui.setting !== v.setting)
            ui = Object.assign({}, ui, {
                selected: v.selected,
                setting: v.setting
            });
    }

    function tone(name: string): color {
        return name === "red" ? Theme.red : name === "orange" ? Theme.orange : name === "yellow" ? Theme.yellow : name === "green" ? Theme.green : name === "cyan" ? Theme.cyan : name === "purple" ? Theme.purple : name === "dim" ? Theme.comment : Style.soft;
    }

    function esc(text: string): string {
        return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function show(screen: string, pick: bool): void {
        if (!open) {
            Dropdowns.closeOthers("recording");
            window.screen = Array.from(Quickshell.screens).find(s => s.name === screen) ?? Quickshell.screens[0];
            flash = "";
            ui = R.initialUi();
            scroller.contentY = 0;
            locked.reload();
            RecordingShared.screen = window.screen.name;
        }
        // Classes and fullscreen modes come from Hyprland's client list.
        Hyprland.refreshToplevels();
        Hyprland.refreshMonitors();
        now = Date.now() / 1000;
        if (pick)
            Qt.callLater(() => root.ui = R.picking(root.ui, root.v));
    }

    function toggle(screen: string): void {
        if (open)
            close();
        else
            show(screen, false);
    }

    // Scrolls the list just enough to show a row of it.
    function reveal(item: Item): void {
        if (!item)
            return;
        const top = item.mapToItem(scrollBody, 0, 0).y;
        if (top < scroller.contentY)
            scroller.contentY = top;
        else if (top + item.height > scroller.contentY + scroller.height)
            scroller.contentY = Math.min(top + item.height - scroller.height, scroller.contentHeight - scroller.height);
    }

    function close(): void {
        RecordingShared.screen = "";
    }

    function say(text: string, colour: color): void {
        flash = text;
        flashColour = colour;
        flashTimer.restart();
    }

    function act(name: string, repeat: bool): void {
        const d = R.decide(v, ui, name, repeat);
        if (d.ui.page !== ui.page)
            scroller.contentY = 0;
        ui = d.ui;
        switch (d.kind) {
        case "run": {
            const process = d.echo ? setter : runner;
            if (process.running) {
                say("desk-replay is still answering the last key.", Theme.orange);
                return;
            }
            process.command = d.command;
            process.running = true;
            break;
        }
        case "open":
            // The panel holds the keyboard; the opened window needs it.
            close();
            Quickshell.execDetached(d.command);
            break;
        case "say":
            say(d.text, Theme.orange);
            break;
        case "close":
            close();
            break;
        }
    }

    // Returns true when the key was used.
    function key(event: var): bool {
        const k = event.key;
        const plain = (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier;
        const always = {
            [Qt.Key_Escape]: "Esc",
            [Qt.Key_Up]: "Up",
            [Qt.Key_Down]: "Down",
            [Qt.Key_Home]: "Home",
            [Qt.Key_End]: "End",
            [Qt.Key_Left]: "Left",
            [Qt.Key_Right]: "Right",
            [Qt.Key_Return]: "Enter",
            [Qt.Key_Enter]: "Enter"
        };
        const letters = {
            [Qt.Key_J]: "J",
            [Qt.Key_K]: "K",
            [Qt.Key_H]: "H",
            [Qt.Key_L]: "L",
            [Qt.Key_B]: "B",
            [Qt.Key_S]: "S",
            [Qt.Key_E]: "E",
            [Qt.Key_O]: "O"
        };
        const name = always[k] ?? (plain ? letters[k] : undefined);
        if (name === undefined)
            return false;
        act(name, event.isAutoRepeat);
        return true;
    }

    Process {
        id: runner

        stderr: StdioCollector {
            id: runErr
        }
        onExited: code => {
            if (code !== 0)
                root.say(runErr.text.trim() || `${runner.command.join(" ")} failed (exit ${code}).`, Theme.red);
        }
    }

    // `desk-replay set` on its own, so a setting can change while the
    // runner still waits on the panel's own save.
    Process {
        id: setter

        stdout: StdioCollector {
            id: setOut
        }
        stderr: StdioCollector {
            id: setErr
        }
        onExited: code => {
            if (code !== 0)
                root.say(setErr.text.trim() || `${setter.command.join(" ")} failed (exit ${code}).`, Theme.red);
            else if (setOut.text.trim() !== "")
                root.say(setOut.text.trim(), Theme.green);
        }
    }

    FileView {
        id: gsrStatusFile

        path: root.memoryShown && root.gsrPid !== null ? `/proc/${root.gsrPid}/status` : ""
        printErrors: false
        onLoaded: root.gsrStatus = text()
        onLoadFailed: root.gsrStatus = ""
    }

    FileView {
        id: meminfoFile

        path: root.memoryShown ? "/proc/meminfo" : ""
        printErrors: false
        onLoaded: root.meminfo = text()
        onLoadFailed: root.meminfo = ""
    }

    Timer {
        interval: 2000
        running: root.memoryShown
        repeat: true
        onTriggered: {
            gsrStatusFile.reload();
            meminfoFile.reload();
        }
    }

    Timer {
        id: flashTimer

        interval: 4000
        onTriggered: root.flash = ""
    }

    // The buffer's fill counts while the panel is open.
    Timer {
        interval: 1000
        running: root.open
        repeat: true
        onTriggered: root.now = Date.now() / 1000
    }

    LockedList {
        id: locked

        area: "recording"
    }

    Component.onCompleted: Dropdowns.add("recording", RecordingShared)

    Connections {
        target: RecordingShared

        function onToggleRequested(screen) {
            root.toggle(screen);
        }
    }

    IpcHandler {
        target: "recording"

        function toggle(): void {
            root.toggle(Hyprland.focusedMonitor?.name ?? "");
        }

        // Opens the panel (or keeps it open) with the target picker selected.
        function pick(): void {
            root.show(RecordingShared.screen !== "" ? RecordingShared.screen : Hyprland.focusedMonitor?.name ?? "", true);
        }
    }

    component Mono: Text {
        color: Theme.comment
        font.family: Theme.fontMono
        font.pixelSize: 11
    }

    component KeyBox: Rectangle {
        id: box

        property var spec

        width: keyText.implicitWidth + 14
        height: keyText.implicitHeight + 4
        radius: 5
        color: Qt.lighter(Theme.background, 1.12)
        border.width: 1
        border.color: Theme.currentLine

        Text {
            id: keyText

            anchors.centerIn: parent
            text: `<font color="${Theme.cyan}">${box.spec.key}</font> ${box.spec.label}`
            textFormat: Text.StyledText
            color: Theme.foreground
            font.family: Theme.fontMono
            font.pixelSize: 11
        }
    }

    // One key of a chord, drawn as the cheat sheet draws keys.
    component Cap: Rectangle {
        property alias text: capText.text

        width: capText.implicitWidth + 14
        height: 19
        radius: 5
        color: Theme.currentLine

        Text {
            id: capText

            anchors.centerIn: parent
            color: Theme.foreground
            font.family: Theme.fontMono
            font.pixelSize: 11
            font.weight: Font.Medium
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
        WlrLayershell.namespace: "desk-recording"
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
            centre: root.open ? Dropdowns.centre("recording", RecordingShared.screen) : -1
            cardWidth: root.panelWidth
            contentHeight: body.implicitHeight

            Column {
                id: body

                x: 1
                y: 1
                width: parent.width - 2
                spacing: 6

                // The title, then the state word and why; those move under
                // the title when they do not fit beside it.
                Item {
                    id: head

                    readonly property bool beside: title.implicitWidth + 10 + metaWidth.implicitWidth <= width - 28

                    width: parent.width
                    height: beside ? title.implicitHeight + 16 : title.implicitHeight + 16 + meta.implicitHeight + 2

                    Text {
                        id: title

                        x: 14
                        y: 12
                        text: root.v.title
                        color: Theme.foreground
                        font.family: Theme.fontUi
                        font.pixelSize: 17
                        font.weight: Font.DemiBold
                    }

                    Text {
                        id: metaWidth

                        visible: false
                        text: meta.text
                        textFormat: Text.StyledText
                        font: meta.font
                    }

                    Text {
                        id: meta

                        x: head.beside ? head.width - 14 - implicitWidth : 14
                        y: head.beside ? title.y + title.baselineOffset - baselineOffset : title.y + title.implicitHeight + 2
                        width: head.beside ? implicitWidth : head.width - 28
                        text: `<font color="${root.tone(root.v.header.colour)}"><b>${root.esc(root.v.header.word)}</b></font>` + (root.v.header.meta !== "" ? ` · ${root.esc(root.v.header.meta)}` : "")
                        textFormat: Text.StyledText
                        wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                        color: Theme.comment
                        font.family: Theme.fontMono
                        font.pixelSize: 12
                    }
                }

                Repeater {
                    model: root.v.strips

                    Strip {
                        required property var modelData

                        tone: modelData.tone
                        parts: modelData.parts
                    }
                }

                Rectangle {
                    visible: root.v.page === "main" && root.v.well !== null
                    x: 12
                    width: parent.width - 24
                    height: wellColumn.implicitHeight + 16
                    radius: 6
                    color: Qt.darker(Theme.background, 1.15)

                    Column {
                        id: wellColumn

                        x: 10
                        y: 8
                        width: parent.width - 20
                        spacing: 6

                        Item {
                            width: parent.width
                            height: wellLeft.implicitHeight

                            Mono {
                                id: wellLeft

                                text: root.v.well?.left ?? ""
                                color: Style.soft
                                font.pixelSize: 12
                            }

                            Mono {
                                anchors.right: parent.right
                                text: root.v.well?.right ?? ""
                                font.pixelSize: 12
                            }
                        }

                        Rectangle {
                            visible: (root.v.well?.fill ?? -1) >= 0
                            width: parent.width
                            height: 8
                            radius: 4
                            color: Style.track

                            Rectangle {
                                width: parent.width * Math.max(0, root.v.well?.fill ?? 0)
                                height: parent.height
                                radius: 4
                                color: Theme.purple
                            }
                        }

                        Repeater {
                            model: root.v.well?.lines ?? []

                            Mono {
                                required property var modelData

                                width: wellColumn.width
                                text: modelData
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                font.pixelSize: 12
                            }
                        }
                    }
                }

                Column {
                    visible: root.v.page === "main"
                    width: parent.width
                    spacing: 3

                    GroupTitle {
                        text: "SHORTCUTS"
                        note: "work over a game too"
                    }

                    Repeater {
                        model: root.v.shortcuts

                        Item {
                            id: shortcut

                            required property var modelData

                            x: 15
                            width: body.width - 30
                            height: Math.max(shortcutLabel.implicitHeight, 19) + 6

                            Text {
                                id: shortcutLabel

                                width: parent.width - caps.width - 10
                                anchors.verticalCenter: parent.verticalCenter
                                text: shortcut.modelData.label
                                wrapMode: Text.Wrap
                                color: shortcut.modelData.dim ? Theme.comment : Theme.foreground
                                font.family: Theme.fontUi
                                font.pixelSize: 13
                            }

                            Row {
                                id: caps

                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 3

                                Repeater {
                                    model: shortcut.modelData.keys

                                    Cap {
                                        required property string modelData

                                        text: modelData
                                    }
                                }
                            }
                        }
                    }
                }

                // The targets and Nix rows, or the Settings page's rows,
                // scroll; what is above and the footer stay. The card grows
                // to Style.panelMaxHeight at most.
                Flickable {
                    id: scroller

                    width: parent.width
                    height: Math.min(scrollBody.implicitHeight, Math.max(0, Style.panelMaxHeight - 2 - y - body.spacing - hints.height))
                    contentWidth: width
                    contentHeight: scrollBody.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: scrollBody

                        width: parent.width
                        spacing: body.spacing

                        Repeater {
                            model: root.v.page === "main" ? root.v.groups : []

                            Column {
                                id: group

                                required property var modelData

                                width: body.width
                                spacing: 3

                                GroupTitle {
                                    text: group.modelData.title
                                    note: group.modelData.note
                                }

                                Repeater {
                                    model: group.modelData.rows

                                    TargetRow {
                                        id: listed

                                        required property var modelData
                                        readonly property bool chosen: modelData.selected

                                        x: 8
                                        width: group.width - 16
                                        row: modelData

                                        onChosenChanged: if (chosen)
                                            Qt.callLater(root.reveal, listed)
                                        Component.onCompleted: if (chosen)
                                            Qt.callLater(root.reveal, listed)
                                    }
                                }
                            }
                        }

                        Column {
                            visible: root.v.page === "main" && root.v.nix.length > 0
                            width: parent.width
                            spacing: 3

                            GroupTitle {
                                text: "SET IN NIX"
                                note: ""
                            }

                            Repeater {
                                model: root.v.nix

                                Item {
                                    id: nixRow

                                    required property var modelData

                                    x: 15
                                    width: body.width - 30
                                    height: nixColumn.implicitHeight + 4

                                    Column {
                                        id: nixColumn

                                        width: parent.width - tag.width - 10
                                        spacing: 1

                                        Text {
                                            width: parent.width
                                            text: nixRow.modelData.label
                                            textFormat: Text.PlainText
                                            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                            color: Theme.comment
                                            font.family: Theme.fontUi
                                            font.pixelSize: 13
                                        }

                                        Mono {
                                            visible: text !== ""
                                            width: parent.width
                                            text: nixRow.modelData.file ?? ""
                                            textFormat: Text.PlainText
                                            wrapMode: Text.WrapAnywhere
                                            font.pixelSize: 10
                                        }
                                    }

                                    NixTag {
                                        id: tag

                                        anchors.right: parent.right
                                        y: 2
                                    }
                                }
                            }
                        }

                        // The Settings page, its spacing tight on purpose:
                        // with up to four codecs each of its states fits
                        // Style.panelMaxHeight without scrolling, the
                        // tallest (saving, under a two-line error) with 10 px
                        // to spare. Five codecs take two lines, and the
                        // scroller takes what is past the card.
                        Column {
                            visible: root.v.page === "settings"
                            width: parent.width
                            spacing: 2

                            Repeater {
                                model: root.v.page === "settings" ? root.v.settings.groups : []

                                Column {
                                    id: settingGroup

                                    required property var modelData

                                    width: body.width
                                    spacing: 2

                                    GroupTitle {
                                        text: settingGroup.modelData.title
                                        note: settingGroup.modelData.note
                                    }

                                    Repeater {
                                        model: settingGroup.modelData.rows

                                        SettingRow {
                                            id: settingRow

                                            required property var modelData
                                            readonly property bool chosen: modelData.selected

                                            x: 8
                                            width: settingGroup.width - 16
                                            row: modelData

                                            onChosenChanged: if (chosen)
                                                Qt.callLater(root.reveal, settingRow)
                                            Component.onCompleted: if (chosen)
                                                Qt.callLater(root.reveal, settingRow)
                                        }
                                    }
                                }
                            }

                            Mono {
                                readonly property var parts: root.v.settings?.ram ?? []

                                visible: parts.length > 0
                                x: 14
                                width: body.width - 28
                                topPadding: 2
                                text: parts.map(p => p.strong ? `<font color="${Style.soft}">${root.esc(p.text)}</font>` : root.esc(p.text)).join("")
                                textFormat: Text.StyledText
                                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                            }
                        }
                    }
                }

                KeyHints {
                    id: hints

                    keys: root.v.hints
                    message: root.flash
                    messageColor: root.flashColour
                }
            }
        }
    }

    // A group's title in capitals, and a note at its right.
    component GroupTitle: Item {
        property alias text: groupText.text
        property alias note: noteText.text

        width: parent ? parent.width : 0
        height: groupText.implicitHeight + 5

        Text {
            id: groupText

            x: 14
            topPadding: 4
            bottomPadding: 1
            color: Theme.comment
            font.family: Theme.fontMono
            font.pixelSize: 11
            font.weight: Font.Medium
            font.letterSpacing: 0.9
        }

        Text {
            id: noteText

            anchors.right: parent.right
            anchors.rightMargin: 14
            topPadding: 4
            color: Theme.comment
            font.family: Theme.fontMono
            font.pixelSize: 11
        }
    }

    // A line over the list: a state, an error, a warning.
    component Strip: Rectangle {
        id: strip

        property string tone
        property var parts: []
        readonly property color ink: tone === "dim" ? Style.soft : root.tone(tone)
        readonly property color fill: root.tone(tone)

        x: 12
        width: parent ? parent.width - 24 : 0
        height: stripText.implicitHeight + 12
        radius: 6
        color: Qt.rgba(fill.r, fill.g, fill.b, tone === "dim" ? 0.16 : 0.13)

        Text {
            id: stripText

            x: 10
            y: 6
            width: parent.width - 20
            text: strip.parts.map(p => p.code ? `<font face="${Theme.fontMono}">${root.esc(p.text)}</font>` : root.esc(p.text)).join("")
            textFormat: Text.StyledText
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            color: strip.ink
            font.family: Theme.fontUi
            font.pixelSize: 12
        }
    }

    // A monitor or a window. Its warning and keys show only while it is
    // selected.
    component TargetRow: Rectangle {
        id: target

        property var row

        height: column.implicitHeight + 12
        radius: 6
        color: row.selected ? Qt.lighter(Theme.background, 1.1) : "transparent"
        border.width: 1
        border.color: row.selected ? Theme.currentLine : "transparent"

        MouseArea {
            anchors.fill: parent
            onClicked: {
                if (target.row.selected)
                    root.act("Enter", false);
                else
                    root.ui = Object.assign({}, root.ui, {
                        selected: target.row.id
                    });
            }
        }

        Column {
            id: column

            x: 7
            y: 6
            width: parent.width - 14
            spacing: 4

            Item {
                width: parent.width
                height: Math.max(name.implicitHeight, chip.height)

                Text {
                    width: 14
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignHCenter
                    text: target.row.glyph
                    color: target.row.current ? Theme.purple : Style.soft
                    font.family: Theme.fontMono
                    font.pixelSize: 13
                }

                Text {
                    id: name

                    // Only the name may elide.
                    x: 22
                    width: Math.min(implicitWidth, parent.width - 22 - (chip.visible ? chip.width + 8 : 0))
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    text: target.row.name
                    textFormat: Text.PlainText
                    color: target.row.current ? Theme.purple : Theme.foreground
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                }

                Rectangle {
                    id: chip

                    readonly property color ink: root.tone(target.row.chip?.colour ?? "dim")

                    visible: target.row.chip !== null
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: chipText.implicitWidth + 14
                    height: chipText.implicitHeight + 2
                    radius: 5
                    color: Qt.rgba(ink.r, ink.g, ink.b, 0.16)

                    Text {
                        id: chipText

                        anchors.centerIn: parent
                        text: target.row.chip?.label ?? ""
                        color: chip.ink
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                    }
                }
            }

            Mono {
                x: 22
                width: column.width - 22
                text: target.row.line
                textFormat: Text.PlainText
                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            }

            Mono {
                visible: text !== ""
                x: 22
                width: column.width - 22
                text: target.row.warn
                textFormat: Text.PlainText
                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                color: Theme.orange
            }

            Flow {
                visible: target.row.keys.length > 0
                x: 22
                width: column.width - 22
                spacing: 6
                topPadding: 1

                Repeater {
                    model: target.row.keys

                    KeyBox {
                        required property var modelData

                        spec: modelData
                    }
                }
            }
        }
    }

    // A setting of the Settings page: its choices as pills, the current one
    // marked, each with its sub-label; all dimmed while it cannot change.
    // Its warning shows whether it is selected or not.
    component SettingRow: Rectangle {
        id: setting

        property var row

        height: settingColumn.implicitHeight + 6
        radius: 6
        color: row.selected ? Qt.lighter(Theme.background, 1.1) : "transparent"
        border.width: 1
        border.color: row.selected ? Theme.currentLine : "transparent"

        Column {
            id: settingColumn

            x: 7
            y: 3
            width: parent.width - 14
            spacing: 2

            Item {
                width: parent.width
                height: pills.implicitHeight

                Text {
                    width: pills.x
                    height: 19
                    verticalAlignment: Text.AlignVCenter
                    text: setting.row.label
                    color: Theme.comment
                    font.family: Theme.fontMono
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    font.letterSpacing: 0.9
                }

                Grid {
                    id: pills

                    x: 66
                    width: parent.width - x
                    // At most four to a line, else two lines (five codecs:
                    // three and two): a pill narrower than a quarter of the
                    // width cuts "HEVC 10-bit".
                    columns: setting.row.chips.length <= 4 ? Math.max(1, setting.row.chips.length) : Math.ceil(setting.row.chips.length / 2)
                    columnSpacing: 5
                    rowSpacing: 3

                    Repeater {
                        model: setting.row.chips

                        Column {
                            id: choice

                            required property var modelData

                            width: (pills.width - pills.columnSpacing * (pills.columns - 1)) / pills.columns
                            spacing: 1

                            Rectangle {
                                id: pill

                                readonly property bool on: choice.modelData.on

                                width: parent.width
                                height: 19
                                radius: height / 2
                                color: on ? Qt.rgba(Theme.purple.r, Theme.purple.g, Theme.purple.b, setting.row.dim ? 0.06 : 0.12) : "transparent"
                                border.width: 1
                                border.color: on && !setting.row.dim ? Theme.purple : setting.row.dim ? Qt.darker(Theme.currentLine, 1.2) : Theme.currentLine

                                Text {
                                    anchors.centerIn: parent
                                    width: Math.min(implicitWidth, parent.width - 8)
                                    elide: Text.ElideRight
                                    text: choice.modelData.label
                                    textFormat: Text.PlainText
                                    color: setting.row.dim ? Theme.comment : pill.on ? Theme.foreground : Style.soft
                                    font.family: Theme.fontMono
                                    font.pixelSize: 11
                                }
                            }

                            Mono {
                                visible: text !== ""
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                text: choice.modelData.sub
                                textFormat: Text.PlainText
                                font.pixelSize: 10
                            }
                        }
                    }
                }
            }

            Mono {
                visible: text !== ""
                x: pills.x
                width: parent.width - x
                text: setting.row.warn
                textFormat: Text.PlainText
                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                color: Theme.orange
            }
        }
    }
}
