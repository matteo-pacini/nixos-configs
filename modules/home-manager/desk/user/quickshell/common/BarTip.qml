import QtQuick
import Quickshell
import qs
import "bar.js" as BarItems

// A bar panel item's tooltip: its name, its chord as keycaps, and one line
// per mouse button or wheel that acts on it (bar.js). One per bar. It shows
// once the pointer has rested on an item for half a second, under the item
// and at least Style.edge inside the monitor, and never while `blocked` (a
// panel open on that bar, which it would cover). It takes no keyboard focus.
PopupWindow {
    id: root

    // The monitor's width, for keeping the tooltip on it.
    required property real screenWidth
    property bool blocked: false

    // The item hovered and its id in bar.js, or null and "".
    property Item target: null
    property string item: ""
    property bool rested: false

    // Called by an item's MouseArea as the pointer enters (`on`) or leaves.
    function hover(on: bool, id: string, over: Item): void {
        if (on) {
            rested = false;
            target = over;
            item = id;
            rest.restart();
        } else if (target === over) {
            rest.stop();
            rested = false;
            target = null;
            item = "";
        }
    }

    // The anchor point, relative to the item, that centres the tooltip under
    // it or, near a side of the monitor, keeps it Style.edge inside. Read
    // when it shows: the anchor is set only then.
    function anchorX(): real {
        const left = target.mapToItem(null, 0, 0).x + Style.barMargin;
        const half = implicitWidth / 2;
        const centre = Math.max(Style.edge + half, Math.min(left + target.width / 2, screenWidth - Style.edge - half));
        return centre - left;
    }

    // KeyHints' font.
    FontMetrics {
        id: hintFont

        font.family: Theme.fontMono
        font.pixelSize: 11
    }

    Timer {
        id: rest

        interval: 500
        onTriggered: {
            if (root.target === null)
                return;
            root.anchor.rect.x = root.anchorX();
            root.anchor.rect.y = root.target.height + Style.belowBar;
            root.rested = true;
        }
    }

    visible: rested && !blocked && target !== null
    color: "transparent"
    // Wide enough for the header and for each hint on its line (KeyHints
    // pads 14 px a side inside the 1 px border).
    implicitWidth: Math.max(190, name.implicitWidth + caps.implicitWidth + 40, ...BarItems.hints(item).map(h => Math.ceil(hintFont.advanceWidth(h[0] + " " + h[1])) + 30))
    implicitHeight: head.height + hints.implicitHeight + 2
    anchor.item: target
    anchor.gravity: Edges.Bottom

    Rectangle {
        anchors.fill: parent
        radius: Style.radius
        color: Style.surface
        border.width: 1
        border.color: Theme.purple

        Item {
            id: head

            x: 1
            y: 1
            width: parent.width - 2
            height: 32

            Text {
                id: name

                x: 13
                anchors.verticalCenter: parent.verticalCenter
                text: BarItems.ITEMS[root.item]?.name ?? ""
                color: Theme.foreground
                font.family: Theme.fontUi
                font.pixelSize: 14
                font.weight: Font.Medium
            }

            Row {
                id: caps

                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Repeater {
                    model: BarItems.ITEMS[root.item]?.chord ?? []

                    Keycap {
                        required property string modelData

                        text: modelData
                    }
                }
            }
        }

        KeyHints {
            id: hints

            x: 1
            y: head.y + head.height
            width: parent.width - 2
            keys: BarItems.hints(root.item)
            stacked: true
        }
    }
}
