import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs
import qs.common
import qs.system
import "system/decode.js" as D
import "system/profile.js" as P

// The system panel, hanging under the bar's system item on one monitor.
// Toggled over IPC (on the focused monitor) or from the bar:
//   qs ipc call system toggle
// The machine drawn (by custom.desk.system.machine), the eGPU link on a host
// with one, then CPU, memory, each GPU, storage and network, as the host's
// description lists them. Read-only: figures come from Sensors, which reads
// sysfs and procfs; with the panel closed it reads only what the bar item and
// its hover list show (see its header).
Scope {
    id: root

    readonly property bool open: SystemPanel.screen !== ""
    readonly property int panelWidth: 420

    readonly property color soft: Style.soft
    readonly property color track: Style.track

    readonly property var s: Sensors.s
    readonly property var desc: Host.system
    readonly property var sections: P.sections(desc)
    readonly property var aurora: P.gpuOf(desc, "aurora")

    // A laptop drawing's inputs: the lid closed (UPower) and mains power on,
    // each null while not read; whether the built-in panel is on and the
    // other outputs that are (Wayland's outputs); each fan's rpm, null for one
    // not read; the CPU section's temperature at warm or above.
    readonly property var lidClosed: s.lidClosed ?? null
    readonly property bool panelOn: Host.internalOutput !== "" && Array.from(Quickshell.screens).some(x => x.name === Host.internalOutput)
    readonly property var displays: Array.from(Quickshell.screens).map(x => x.name).filter(n => n !== Host.internalOutput).sort((a, b) => a.localeCompare(b, undefined, {
            numeric: true
        }))
    readonly property var rpm: s.fans ?? []
    readonly property bool hot: Sensors.heat(desc.cpu?.temperature ?? "", s.cpuTemp ?? null) >= 1
    readonly property var ac: s.ac ?? null

    // The drawing for each `machine` key. A key not here draws nothing.
    readonly property var machines: ({
            "um890-deg1": um890Deg1,
            "mbp16-m1max": mbp16M1max
        })
    property int current: 0
    property bool details: false

    function toggle(screen: string): void {
        if (open) {
            close();
            return;
        }
        Dropdowns.closeOthers("system");
        window.screen = Array.from(Quickshell.screens).find(s => s.name === screen) ?? Quickshell.screens[0];
        current = 0;
        details = false;
        SystemPanel.screen = window.screen.name;
    }

    function close(): void {
        SystemPanel.screen = "";
    }

    // Returns true when the key was used.
    function key(k: int): bool {
        if (k === Qt.Key_Escape) {
            if (details)
                details = false;
            else
                close();
        } else if (k === Qt.Key_Down) {
            current = Math.min(sections.length - 1, current + 1);
        } else if (k === Qt.Key_Up) {
            current = Math.max(0, current - 1);
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
            details = !details;
        } else {
            return false;
        }
        return true;
    }

    function temp(t: var): string {
        return t === null || t === undefined ? "–" : `${Math.round(t)} °C`;
    }

    function heatColor(level: int): color {
        return level === 2 ? Theme.red : level === 1 ? Theme.orange : root.soft;
    }

    function percent(used: var, total: var): var {
        return used === null || used === undefined || !total ? null : used / total * 100;
    }

    function known(x: var): bool {
        return x !== null && x !== undefined;
    }

    // "0.07 / 2" under 4 GiB, "5.1 / 16" above.
    function gibPair(used: var, total: var): string {
        if (!known(used) || !known(total))
            return "–";
        const digits = total < 4 * 1073741824 ? 2 : 1;
        const g = x => String(Number((x / 1073741824).toFixed(digits)));
        return `${g(used)} / ${g(total)} GiB`;
    }

    onOpenChanged: if (!open)
        details = false

    Component.onCompleted: Dropdowns.add("system", SystemPanel)

    Connections {
        target: SystemPanel

        function onToggleRequested(screen) {
            root.toggle(screen);
        }
    }

    IpcHandler {
        target: "system"

        function toggle(): void {
            root.toggle(Hyprland.focusedMonitor?.name ?? "");
        }
    }

    component Mono: Text {
        color: Theme.comment
        font.family: Theme.fontMono
        font.pixelSize: 11
    }

    component Pill: Rectangle {
        property string text
        property color tone: Theme.comment

        width: pillText.implicitWidth + 14
        height: pillText.implicitHeight + 2
        radius: height / 2
        color: "transparent"
        border.width: 1
        border.color: tone

        Mono {
            id: pillText

            anchors.centerIn: parent
            text: parent.text
            color: parent.tone
            font.pixelSize: 10
        }
    }

    // A section's title line: name, what it is, tags, and its temperature
    // at the right, coloured by its limit.
    component Head: Item {
        id: head

        property string title
        property string sub
        property var pills: []
        property string temp: ""
        property int heat: 0

        width: parent.width
        height: titleText.implicitHeight

        Text {
            id: titleText

            text: head.title
            textFormat: Text.PlainText
            color: Theme.foreground
            font.family: Theme.fontUi
            font.pixelSize: 14
            font.weight: Font.DemiBold
        }

        Mono {
            x: titleText.implicitWidth + 8
            anchors.baseline: titleText.baseline
            width: Math.max(0, tail.x - x - 8)
            elide: Text.ElideRight
            text: head.sub
            textFormat: Text.PlainText
        }

        Row {
            id: tail

            anchors.right: parent.right
            anchors.verticalCenter: titleText.verticalCenter
            spacing: 8

            Repeater {
                model: head.pills

                Pill {
                    required property var modelData

                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData[0]
                    tone: modelData[1]
                }
            }

            Text {
                visible: head.temp !== ""
                anchors.verticalCenter: parent.verticalCenter
                text: head.temp
                color: root.heatColor(head.heat)
                font.family: Theme.fontMono
                font.pixelSize: 13
                font.weight: Font.Medium
            }
        }
    }

    // Label and value pairs: [label, value, heat, nix].
    component Pairs: Grid {
        id: pairs

        property var rows: []

        columns: 2
        columnSpacing: 10
        rowSpacing: 1

        Repeater {
            model: pairs.rows.length * 2

            Item {
                id: cell

                required property int index
                readonly property var row: pairs.rows[Math.floor(index / 2)]
                readonly property bool isLabel: index % 2 === 0

                width: isLabel ? pairs.labelWidth : Math.max(0, pairs.width - pairs.labelWidth - pairs.columnSpacing)
                height: Math.max(labelText.implicitHeight, valueRow.implicitHeight)

                Mono {
                    id: labelText

                    visible: cell.isLabel
                    text: cell.row[0]
                }

                Row {
                    id: valueRow

                    visible: !cell.isLabel
                    width: parent.width
                    spacing: 6

                    Mono {
                        width: Math.min(implicitWidth, valueRow.width - (tag.visible ? tag.width + 6 : 0))
                        elide: Text.ElideRight
                        text: cell.row[1]
                        textFormat: Text.PlainText
                        color: root.heatColor(cell.row[2] ?? 0)
                    }

                    NixTag {
                        id: tag

                        pixelSize: 10
                        visible: cell.row[3] === true
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }

        readonly property real labelWidth: Math.ceil(Math.max(0, ...rows.map(r => monoMetrics.advanceWidth(r[0]))))
    }

    FontMetrics {
        id: monoMetrics

        font.family: Theme.fontMono
        font.pixelSize: 11
    }

    // A label, a thin bar and a value, for swap and the volumes.
    component BarRow: Item {
        id: barRow

        property string label
        property var value: null
        property string text

        width: parent.width
        height: barValue.implicitHeight

        Mono {
            width: 62
            elide: Text.ElideRight
            text: barRow.label
            textFormat: Text.PlainText
        }

        Rectangle {
            x: 72
            anchors.verticalCenter: parent.verticalCenter
            width: barRow.width - x - barValue.implicitWidth - 10
            height: 5
            radius: 3
            color: root.track

            Rectangle {
                width: parent.width * Math.max(0, Math.min(1, (barRow.value ?? 0) / 100))
                height: parent.height
                radius: 3
                color: (barRow.value ?? 0) >= 90 ? Theme.pink : Theme.purple
            }
        }

        Mono {
            id: barValue

            anchors.right: parent.right
            text: barRow.text
            color: root.soft
        }
    }

    // One section: a highlight while it is the current one, then its rows.
    component Section: Rectangle {
        id: section

        required property string name
        default property alias body: inner.data

        readonly property bool selected: root.sections[root.current] === name

        visible: root.sections.includes(name)
        width: parent.width
        height: inner.implicitHeight + 22
        color: selected ? Qt.rgba(Theme.currentLine.r, Theme.currentLine.g, Theme.currentLine.b, 0.45) : "transparent"

        Rectangle {
            width: parent.width
            height: 1
            color: Theme.currentLine
        }

        Rectangle {
            visible: section.selected
            y: 1
            width: 2
            height: parent.height - 1
            color: Theme.purple
        }

        MouseArea {
            anchors.fill: parent
            onClicked: {
                const at = root.sections.indexOf(section.name);
                if (root.current === at)
                    root.details = !root.details;
                else
                    root.current = at;
            }
        }

        Column {
            id: inner

            x: 14
            y: 11
            width: parent.width - 28
            spacing: 8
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
        WlrLayershell.namespace: "desk-system"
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
                // Of a held key's auto-repeats, only the arrows' act.
                if (event.isAutoRepeat && event.key !== Qt.Key_Up && event.key !== Qt.Key_Down)
                    return;
                if (root.key(event.key))
                    event.accepted = true;
            }
        }

        DropCard {
            centre: root.open ? Dropdowns.centre("system", SystemPanel.screen) : -1
            cardWidth: root.panelWidth
            contentHeight: content.implicitHeight

            Column {
                id: content

                x: 1
                y: 1
                width: parent.width - 2

                Loader {
                    width: parent.width
                    sourceComponent: root.machines[root.desc.machine] ?? null
                }

                // The cable hop: what was negotiated against what the port
                // can do, and the honest power sum.
                Row {
                    visible: P.has(root.desc, "amdgpu-dgpu")
                    readonly property var link: root.s.link ?? {}
                    readonly property var power: root.s.egpuPresent && root.s.egpuAwake && root.known(root.s.packageW) && root.known(root.s.egpuPower) ? Math.round(root.s.packageW + root.s.egpuPower) : null

                    anchors.horizontalCenter: parent.horizontalCenter
                    bottomPadding: 10
                    spacing: 12

                    Mono {
                        visible: !(root.s.egpuPresent ?? true)
                        text: "no card on the OCuLink port"
                    }

                    Mono {
                        visible: (root.s.egpuPresent ?? false) && !!parent.link.gen
                        text: `PCIe ${parent.link.gen}.0 ×${parent.link.width}`
                        color: root.soft
                        font.weight: Font.Medium
                    }

                    Mono {
                        visible: (root.s.egpuPresent ?? false) && (parent.link.state ?? "") !== ""
                        text: parent.link.state === "full" ? "full width" : parent.link.state === "saving" ? "power-saving, card's choice" : parent.link.width < parent.link.maxWidth ? `reduced, port can do ×${parent.link.maxWidth}` : `reduced, port can do PCIe ${parent.link.maxGen}.0`
                        color: parent.link.state === "full" ? Theme.green : parent.link.state === "reduced" ? Theme.orange : Theme.comment
                    }

                    Mono {
                        visible: parent.power !== null && parent.link.state !== "reduced"
                        text: `≈ ${parent.power} W chip + card`
                    }
                }

                Section {
                    name: "cpu"

                    Head {
                        title: "CPU"
                        sub: [root.s.cpuModel, root.s.threadCount ? `${root.s.threadCount} threads` : ""].filter(x => x).join(" · ")
                        temp: root.temp(root.s.cpuTemp)
                        heat: Sensors.heat(root.desc.cpu?.temperature ?? "", root.s.cpuTemp)
                    }

                    Row {
                        width: parent.width
                        spacing: 12

                        Ring {
                            value: root.s.cpuLoad ?? null
                            label: "load"
                        }

                        Pairs {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 66 - 12
                            rows: {
                                const s = root.s;
                                const clusters = s.clusters ?? [];
                                const rows = clusters.length ? clusters.map(c => [`${c.name} ×${c.cpus}`, (root.known(c.clock) && root.known(c.scalingMax) ? `${D.ghz(c.clock)} GHz · ${D.ghz(c.scalingMax)} max` : "–") + ` · ${root.temp(c.temp)}`, Sensors.heat(c.temperature, c.temp), c.capNix]) : [["clock", root.known(s.clockAvg) && root.known(s.scalingMax) ? `${D.ghz(s.clockAvg)} GHz avg · ${D.ghz(s.scalingMax)} max` : "–", 0, s.capNix === true]];
                                if (P.has(root.desc, "amdgpu-apu"))
                                    rows.push(["hottest core", root.temp(s.cpuHottest), Sensors.heat("core", s.cpuHottest)], ["package", root.known(s.packageW) ? `${Math.round(s.packageW)} W` : "–"]);
                                for (const pw of s.power ?? [])
                                    rows.push([pw.label, root.known(pw.watts) ? `${pw.watts.toFixed(1)} W` : "–"]);
                                if ((root.desc.fans ?? []).length)
                                    rows.push(["fans", P.rpmText(s.fans ?? [])]);
                                return rows;
                            }
                        }
                    }

                    // One bar per thread, grouped by cluster once the
                    // clusters say which kind of core they are
                    // (P.threadBars). The Repeaters take counts, not the
                    // groups themselves, so a new reading keeps the
                    // delegates and the hover.
                    Item {
                        id: threads

                        readonly property var bars: P.threadBars(root.desc, root.s.threads ?? [])
                        readonly property int count: bars.groups.reduce((n, g) => n + g.bars.length, 0)
                        readonly property real barWidth: count ? (width - 9 * (bars.groups.length - 1) - 3 * (count - bars.groups.length)) / count : 0
                        // The hovered bar, [group, bar], and its centre.
                        property var tip: null
                        property real tipX: 0
                        readonly property string tipText: tip ? bars.groups[tip[0]]?.bars[tip[1]]?.tip ?? "" : ""

                        function roleColor(role: string): color {
                            return role === "busy" ? Theme.pink : role === "efficiency" ? Theme.cyan : Theme.purple;
                        }

                        width: parent.width
                        height: groupRow.implicitHeight

                        Row {
                            id: groupRow

                            spacing: 9

                            Repeater {
                                model: threads.bars.groups.length

                                Column {
                                    id: group

                                    required property int index
                                    readonly property var entry: threads.bars.groups[index]

                                    spacing: 3

                                    Row {
                                        id: groupBars

                                        height: 26
                                        spacing: 3

                                        Repeater {
                                            model: group.entry?.bars.length ?? 0

                                            Item {
                                                id: barItem

                                                required property int index
                                                readonly property var bar: group.entry?.bars[index] ?? null

                                                width: threads.barWidth
                                                height: groupBars.height

                                                Rectangle {
                                                    anchors.bottom: parent.bottom
                                                    width: parent.width
                                                    height: Math.max(2, parent.height * Math.max(barItem.bar?.load ?? 0, 6) / 100)
                                                    radius: 2
                                                    color: threads.roleColor(barItem.bar?.role ?? "")
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    enabled: threads.bars.grouped
                                                    hoverEnabled: true
                                                    acceptedButtons: Qt.NoButton
                                                    onContainsMouseChanged: {
                                                        if (containsMouse) {
                                                            threads.tip = [group.index, barItem.index];
                                                            threads.tipX = barItem.mapToItem(threads, barItem.width / 2, 0).x;
                                                        } else if (threads.tip && threads.tip[0] === group.index && threads.tip[1] === barItem.index) {
                                                            threads.tip = null;
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Mono {
                                        visible: threads.bars.grouped
                                        width: groupBars.width
                                        horizontalAlignment: Text.AlignHCenter
                                        elide: Text.ElideRight
                                        text: group.entry?.label ?? ""
                                        textFormat: Text.PlainText
                                        color: group.entry?.kind === "efficiency" ? Theme.cyan : Theme.comment
                                        font.pixelSize: 10
                                    }
                                }
                            }
                        }

                        Rectangle {
                            visible: threads.tipText !== ""
                            x: Math.max(0, Math.min(threads.tipX - width / 2, threads.width - width))
                            y: -height - 4
                            width: tipLabel.implicitWidth + 16
                            height: tipLabel.implicitHeight + 8
                            radius: 6
                            color: Theme.background
                            border.width: 1
                            border.color: Theme.currentLine

                            Mono {
                                id: tipLabel

                                anchors.centerIn: parent
                                text: threads.tipText
                                textFormat: Text.PlainText
                                color: root.soft
                            }
                        }
                    }

                    Flow {
                        visible: threads.bars.legend.length > 0
                        width: parent.width
                        spacing: 16

                        Repeater {
                            model: threads.bars.legend.length

                            Row {
                                id: legendKey

                                required property int index
                                readonly property var entry: threads.bars.legend[index] ?? ["", ""]

                                spacing: 6

                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 8
                                    height: 11
                                    radius: 2
                                    color: threads.roleColor(legendKey.entry[1])
                                }

                                Mono {
                                    text: legendKey.entry[0]
                                }
                            }
                        }
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "cpu"
                        width: parent.width
                        rows: {
                            const s = root.s;
                            const clusters = s.clusters ?? [];
                            const limit = (scaling, max) => scaling < max ? `${D.ghz(scaling)} GHz of ${D.ghz(max, 2)} possible` : `none, ${D.ghz(max, 2)} GHz`;
                            const rows = [];
                            if (clusters.length) {
                                const governors = [...new Set(clusters.map(c => c.governor).filter(x => x))];
                                rows.push(["policy", governors.length > 1 ? clusters.map(c => `${c.name} ${c.governor || "–"}`).join(" · ") : governors[0] ?? "–"]);
                                for (const c of clusters)
                                    if (root.known(c.scalingMax) && root.known(c.cpuinfoMax))
                                        rows.push([`${c.name} limit`, limit(c.scalingMax, c.cpuinfoMax), 0, c.capNix]);
                                if (clusters.some(c => c.capNix))
                                    rows.push(["set in", s.capFile]);
                            } else {
                                rows.push(["policy", [s.governor, s.epp].filter(x => x).join(" · ") || "–"]);
                                if (root.known(s.scalingMax) && root.known(s.cpuinfoMax))
                                    rows.push(["limit", limit(s.scalingMax, s.cpuinfoMax), 0, s.capNix === true]);
                                if (s.capNix)
                                    rows.push(["set in", s.capFile]);
                            }
                            rows.push(["load average", s.loadavg || "–"]);
                            return rows;
                        }
                    }
                }

                Section {
                    name: "mem"

                    Head {
                        readonly property var dimms: root.s.dimms ?? []

                        title: "Memory"
                        sub: dimms.length ? `${dimms.length} modules` : root.desc.memory?.unified ? "unified, shared with the GPU" : ""
                        temp: dimms.length ? dimms.map(t => Math.round(t)).join(" · ") + " °C" : ""
                        heat: Sensors.heat("dimm", dimms.length ? Math.max(...dimms) : null)
                    }

                    Row {
                        width: parent.width
                        spacing: 12

                        Ring {
                            value: root.percent(root.s.memUsed, root.s.memTotal)
                            label: "used"
                        }

                        Pairs {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 66 - 12
                            rows: [["in use", root.gibPair(root.s.memUsed, root.s.memTotal)], ["cached", root.known(root.s.memCached) ? `${D.gib(root.s.memCached)} GiB` : "–"]]
                        }
                    }

                    BarRow {
                        label: "swap"
                        value: root.percent(root.s.swapUsed, root.s.swapTotal)
                        text: root.s.swapTotal ? root.gibPair(root.s.swapUsed, root.s.swapTotal) : "none"
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "mem"
                        width: parent.width
                        rows: [["available", root.known(root.s.memAvailable) ? `${D.gib(root.s.memAvailable)} GiB` : "–"], ["buffers", root.known(root.s.memBuffers) ? `${D.gib(root.s.memBuffers)} GiB` : "–"], ["shared", root.known(root.s.memShared) ? `${D.gib(root.s.memShared)} GiB` : "–"]]
                    }
                }

                Section {
                    id: egpuSection

                    name: "egpu"

                    readonly property bool present: root.s.egpuPresent ?? true
                    readonly property bool awake: present && (root.s.egpuAwake ?? true)

                    Head {
                        title: "eGPU"
                        sub: egpuSection.present ? root.s.egpuName ?? "" : ""
                        pills: {
                            const s = root.s;
                            if (!egpuSection.present)
                                return [["not connected", Theme.red]];
                            if (!egpuSection.awake)
                                return [["asleep", Theme.comment]];
                            if ((s.throttle ?? []).length > 0)
                                return [[`throttling: ${s.throttle.join(", ")}`, Theme.red]];
                            if ((s.egpuDriving ?? []).length > 0)
                                return [[`driving ${s.egpuDriving.join(", ")}`, Theme.green]];
                            return [];
                        }
                        temp: egpuSection.awake ? root.temp(root.s.egpuEdge) : ""
                        heat: Math.max(Sensors.heat("edge", root.s.egpuEdge), Sensors.heat("junction", root.s.egpuJunction))
                    }

                    Mono {
                        visible: !egpuSection.awake
                        width: parent.width
                        wrapMode: Text.Wrap
                        topPadding: 2
                        bottomPadding: 4
                        font.pixelSize: 12
                        text: !egpuSection.present ? ((root.s.igpuDriving ?? []).length > 0 ? `Displays are driven by the ${root.s.igpuName || "iGPU"}.` : "No card on the OCuLink port.") : "The card is powered down; its figures return when it wakes."
                    }

                    Row {
                        visible: egpuSection.awake
                        width: parent.width
                        spacing: 12

                        Row {
                            id: egpuRings

                            spacing: 8

                            Ring {
                                value: root.s.egpuLoad ?? null
                                label: "load"
                            }

                            Ring {
                                value: root.percent(root.s.egpuVramUsed, root.s.egpuVramTotal)
                                label: "vram"
                            }
                        }

                        Pairs {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - egpuRings.width - 12
                            rows: {
                                const s = root.s;
                                return [["junction", root.temp(s.egpuJunction), Sensors.heat("junction", s.egpuJunction)], ["memory", root.temp(s.egpuMem), Sensors.heat("mem", s.egpuMem)], ["fan", root.known(s.fanRpm) ? `${s.fanRpm} rpm` + (root.known(s.fanPct) ? ` · ${Math.round(s.fanPct)}%` : "") : "–"], ["power", root.known(s.egpuPower) ? `${s.egpuPower} W` : "–"], ["clocks", root.known(s.coreClock) ? `${s.coreClock} · ${s.memClock ?? "–"} MHz` : "–"], ["voltage", root.known(s.voltGfx) ? `${(s.voltGfx / 1000).toFixed(3)} V` : "–"]];
                            }
                        }
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "egpu" && egpuSection.awake
                        width: parent.width
                        rows: {
                            const s = root.s;
                            const vr = s.egpuVr ?? [];
                            const rows = [["edge", root.temp(s.egpuEdge), Sensors.heat("edge", s.egpuEdge)], ["regulators", vr.length && vr.every(x => root.known(x)) ? `${vr.join(" · ")} °C  (gfx · soc · mem)` : "–"], ["voltages", root.known(s.voltSoc) && root.known(s.voltMem) ? `SoC ${(s.voltSoc / 1000).toFixed(2)} V · memory ${(s.voltMem / 1000).toFixed(2)} V` : "–"], ["vram", root.gibPair(s.egpuVramUsed, s.egpuVramTotal)], ["power limit", root.known(s.egpuCap) ? `${Math.round(s.egpuCap)} W` : "–"], ["fan control", s.fanControl || "–"]];
                            if (s.lactFile)
                                rows.push(["LACT daemon", `set in ${s.lactFile}`, 0, true]);
                            if ((s.linkErrors ?? 0) > 0)
                                rows.push(["link errors", `${s.linkErrors} since boot`, 1]);
                            return rows;
                        }
                    }
                }

                Section {
                    name: "igpu"

                    Head {
                        title: "iGPU"
                        sub: root.s.igpuName ?? ""
                        temp: root.temp(root.s.igpuTemp)
                        heat: Sensors.heat("igpu", root.s.igpuTemp)
                    }

                    Row {
                        width: parent.width
                        spacing: 12

                        Row {
                            id: igpuRings

                            spacing: 8

                            Ring {
                                value: root.s.igpuLoad ?? null
                                label: "load"
                            }

                            Ring {
                                value: root.percent(root.s.igpuVramUsed, root.s.igpuVramTotal)
                                label: "vram"
                            }
                        }

                        Pairs {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - igpuRings.width - 12
                            rows: [["vram", root.gibPair(root.s.igpuVramUsed, root.s.igpuVramTotal)], ["clock", root.known(root.s.igpuClock) ? `${Math.round(root.s.igpuClock)} MHz` : "–"], ["voltage", root.known(root.s.igpuVolt) ? `${root.s.igpuVolt.toFixed(2)} V` : "–"]]
                        }
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "igpu"
                        width: parent.width
                        rows: [["northbridge", root.known(root.s.igpuVoltNb) ? `${root.s.igpuVoltNb.toFixed(2)} V` : "–"], ["drives", (root.s.igpuDriving ?? []).join(", ") || "no display"]]
                    }
                }

                // The Apple GPU (Aurora's driver): load from its busy time,
                // the clock it asked for, its power and its share of the
                // unified memory.
                Section {
                    name: "gpu"

                    Head {
                        title: "GPU"
                        sub: [root.aurora?.name ?? "", root.aurora?.cores ? `${root.aurora.cores} cores` : ""].filter(x => x).join(" · ")
                        temp: root.temp(root.s.temps?.[root.aurora?.temperature] ?? null)
                        heat: Sensors.heat(root.aurora?.temperature ?? "", root.s.temps?.[root.aurora?.temperature] ?? null)
                    }

                    Row {
                        width: parent.width
                        spacing: 12

                        Row {
                            id: gpuRings

                            spacing: 8

                            Ring {
                                value: root.s.gpuLoad ?? null
                                label: "load"
                            }

                            Ring {
                                value: root.percent(root.s.gpu?.resident ?? null, root.s.gpu?.limit ?? null)
                                label: "memory"
                            }
                        }

                        Pairs {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - gpuRings.width - 12
                            rows: {
                                const g = root.s.gpu ?? {};
                                return [["memory", root.gibPair(g.resident ?? null, g.limit ?? null)], ["clock", root.known(g.clockMHz) ? `${Math.round(g.clockMHz)} MHz requested` : "–"], ["power", root.known(g.powerW) ? `${g.powerW.toFixed(1)} W` : "–"]];
                            }
                        }
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "gpu"
                        width: parent.width
                        rows: {
                            const g = root.s.gpu ?? {};
                            return [["committed", root.known(g.committed) ? `${D.gib(g.committed)} GiB` : "–"], ["per program", root.known(g.clientLimit) ? `${D.gib(g.clientLimit)} GiB at most` : "–"]];
                        }
                    }

                    Mono {
                        visible: root.details && root.sections[root.current] === "gpu"
                        width: parent.width
                        wrapMode: Text.Wrap
                        text: "Not shown: the driver's utilisation and temperature counters, whose encoding is not known."
                    }
                }

                Section {
                    name: "storage"

                    Head {
                        title: "Storage and network"
                        sub: root.known(root.s.nvmeSize) ? `NVMe ${Math.round(root.s.nvmeSize / 1e12)} TB` : "NVMe"
                        temp: root.temp(root.s.nvmeTemp)
                        heat: Sensors.heat("nvme", root.s.nvmeTemp)
                    }

                    Repeater {
                        model: root.s.volumes ?? []

                        BarRow {
                            required property var modelData

                            label: modelData.target.startsWith("/mnt/") ? modelData.target.slice(5) : modelData.target
                            value: root.percent(modelData.used, modelData.size)
                            text: D.diskPair(modelData.used, modelData.size)
                        }
                    }

                    Pairs {
                        width: parent.width
                        rows: [["disk", root.known(root.s.readBps) ? `read ${D.rate(root.s.readBps)} · write ${D.rate(root.s.writeBps)}` : "–"], ["network", root.known(root.s.rxBps) ? `↓ ${D.rate(root.s.rxBps)} · ↑ ${D.rate(root.s.txBps)}` : "–"]]
                    }

                    Pairs {
                        visible: root.details && root.sections[root.current] === "storage"
                        width: parent.width
                        rows: [["disk busy", root.known(root.s.diskBusy) ? `${Math.round(root.s.diskBusy)}%` : "–"], ["uplink", root.s.uplink || "none"]]
                    }
                }

                KeyHints {
                    keys: root.details ? [["↑↓", "section"], ["Enter", "close details"], ["Esc", "back"]] : [["↑↓", "section"], ["Enter", "details"], ["Esc", "close"]]
                }
            }
        }
    }

    Component {
        id: um890Deg1

        Item {
            implicitHeight: machine.height + 16

            Machine {
                id: machine

                x: 12
                y: 12
                width: parent.width - 24
                height: implicitHeight * width / implicitWidth
                egpu: root.s.egpuPresent ?? true
                rpm: root.s.egpuAwake ? root.s.fanRpm ?? 0 : 0
                hot: (root.s.egpuLoad ?? 0) > 60
                running: root.open
            }
        }
    }

    Component {
        id: mbp16M1max

        Item {
            implicitHeight: mbp16.height + 16

            MachineMbp16 {
                id: mbp16

                x: 12
                y: 12
                width: parent.width - 24
                height: implicitHeight * width / implicitWidth
                lidClosed: root.lidClosed === true
                panelOn: root.panelOn
                displays: root.displays
                rpm: root.rpm
                hot: root.hot
                ac: root.ac === true
                running: root.open
            }
        }
    }
}
