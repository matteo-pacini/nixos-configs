import QtQuick
import QtQuick.Shapes
import qs
import qs.common
import "mbp16.js" as M

// The MacBook Pro 16 from the front, lid open or shut, with up to two
// external displays on purple cables and the charger cable while on mains.
// The internal screen is lit only while `panelOn`. Exhaust rises behind the
// machine while a fan turns, one wisp pair per fan (fan 1 on the left),
// drifting at that fan's rpm, only while `running`; `hot` gives it the pink
// accents of high heat.
Item {
    id: root

    property bool lidClosed: false
    property bool panelOn: false
    // Output names, in the order to draw them.
    property var displays: []
    // [fan 1, fan 2] in rpm; null for one not read.
    property var rpm: []
    property bool hot: false
    property bool ac: false
    property bool running: false

    // Anodised aluminium, glass and recessed plastic, not palette colours:
    // they draw the hardware's own finish (as in Machine.qml).
    readonly property color metal: "#3b3e4f"
    readonly property color metalHigh: "#565a70"
    readonly property color dark: "#20222c"
    readonly property color glass: "#191a21"
    readonly property color screenOff: "#121318"
    readonly property color soft: Style.soft
    readonly property color edge: hot ? Theme.pink : Theme.comment

    readonly property var layout: M.layout(displays)
    readonly property real ox: layout.x
    property real phase1: 0
    property real phase2: 0

    implicitWidth: 392
    implicitHeight: Math.round(implicitWidth * 128 / 392)

    // 20 steps a second, not every frame: each step redraws the panel's
    // whole-monitor window. A step stays under half the wisps' dash period
    // up to the fans' 5776 rpm (the mbp16-machine check).
    Timer {
        interval: 50
        running: root.running && (M.speed(root.rpm[0]) > 0 || M.speed(root.rpm[1]) > 0)
        repeat: true
        onTriggered: {
            root.phase1 = M.drift(root.phase1, root.rpm[0], interval / 1000);
            root.phase2 = M.drift(root.phase2, root.rpm[1], interval / 1000);
        }
    }

    component Box: Shape {
        id: box

        property real bx
        property real by
        property real bw
        property real bh
        property real br: 0
        property color fill
        property color stroke: "transparent"
        property real line: 1

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            fillColor: box.fill
            strokeColor: box.stroke
            strokeWidth: box.line

            PathRectangle {
                x: box.bx
                y: box.by
                width: box.bw
                height: box.bh
                radius: box.br
            }
        }
    }

    // An open path in SVG syntax.
    component Stroke: Shape {
        id: stroke

        property string path
        property color stroke
        property real line: 1

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            fillColor: "transparent"
            strokeColor: stroke.stroke
            strokeWidth: stroke.line
            capStyle: ShapePath.RoundCap

            PathSvg {
                path: stroke.path
            }
        }
    }

    component Label: Text {
        property real cx
        property real base

        x: cx - implicitWidth / 2
        y: base - baselineOffset
        color: root.soft
        font.family: Theme.fontMono
        font.pixelSize: 8
        font.letterSpacing: 1
    }

    // A lit screen's face: the desktop's purple into dark.
    component Screen: Shape {
        id: screen

        property real sx
        property real sy
        property real sw
        property real sh

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: "transparent"
            fillGradient: LinearGradient {
                x1: screen.sx
                y1: screen.sy
                x2: screen.sx + 0.4 * screen.sw
                y2: screen.sy + screen.sh

                GradientStop {
                    position: 0
                    color: "#4a3a70"
                }

                GradientStop {
                    position: 1
                    color: "#1f2030"
                }
            }

            PathRectangle {
                x: screen.sx
                y: screen.sy
                width: screen.sw
                height: screen.sh
                radius: 2
            }
        }
    }

    // One fan's exhaust: two dashed wisps rising from (x, y), the second half
    // a period ahead of the first.
    component Wisps: Item {
        id: wisps

        property real wx
        property real wy
        property real rpm
        property real phase

        anchors.fill: parent
        visible: M.speed(rpm) > 0

        Repeater {
            model: [[-3, 0], [3, M.PERIOD / 2]]

            Shape {
                id: wisp

                required property var modelData

                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                opacity: root.hot ? 0.8 : 0.55

                ShapePath {
                    fillColor: "transparent"
                    strokeColor: root.hot ? Theme.pink : root.soft
                    strokeWidth: 1.4
                    capStyle: ShapePath.RoundCap
                    strokeStyle: ShapePath.DashLine
                    // In stroke widths: 3 and 4 drawing units.
                    dashPattern: [3 / 1.4, 4 / 1.4]
                    dashOffset: M.dashOffset(wisps.phase + wisp.modelData[1]) / 1.4

                    PathSvg {
                        path: M.wisp(wisps.wx + wisp.modelData[0], wisps.wy)
                    }
                }
            }
        }
    }

    Item {
        width: 392
        height: 128
        scale: root.width / 392
        transformOrigin: Item.TopLeft

        // Lid open: the screen in its glass bezel, the notch, the base's
        // front edge with its thumb scoop.
        Item {
            anchors.fill: parent
            visible: !root.lidClosed

            Box {
                bx: root.ox + 16
                by: 30
                bw: 100
                bh: 68
                br: 5
                fill: root.glass
                stroke: root.edge
                line: 1.2
            }

            Box {
                bx: root.ox + 19
                by: 33
                bw: 94
                bh: 62
                br: 2
                fill: root.screenOff
            }

            Screen {
                visible: root.panelOn
                sx: root.ox + 19
                sy: 33
                sw: 94
                sh: 62
            }

            Box {
                bx: root.ox + 60.5
                by: 33
                bw: 11
                bh: 3
                br: 1.2
                fill: root.glass
            }

            Box {
                bx: root.ox + 12
                by: 98
                bw: 108
                bh: 6
                br: 2
                fill: root.metal
                stroke: root.edge
            }

            Stroke {
                path: `M${root.ox + 58} 98.5Q${root.ox + 66} 101.1 ${root.ox + 74} 98.5`
                stroke: root.dark
                line: 1.1
            }

            Wisps {
                wx: root.ox + 30
                wy: 28
                rpm: root.rpm[0] ?? 0
                phase: root.phase1
            }

            Wisps {
                wx: root.ox + 102
                wy: 28
                rpm: root.rpm[1] ?? 0
                phase: root.phase2
            }
        }

        // Lid shut: the closed slab, the seam between lid and base, the
        // scoop in the lid's front edge.
        Item {
            anchors.fill: parent
            visible: root.lidClosed

            Box {
                bx: root.ox + 12
                by: 92
                bw: 108
                bh: 12
                br: 3
                fill: root.metal
                stroke: root.edge
                line: 1.2
            }

            Stroke {
                path: `M${root.ox + 16} 98L${root.ox + 116} 98`
                stroke: root.metalHigh
                line: 1.2
            }

            Stroke {
                path: `M${root.ox + 58} 92.6Q${root.ox + 66} 95.8 ${root.ox + 74} 92.6`
                stroke: root.dark
                line: 1.2
            }

            Wisps {
                wx: root.ox + 30
                wy: 90
                rpm: root.rpm[0] ?? 0
                phase: root.phase1
            }

            Wisps {
                wx: root.ox + 102
                wy: 90
                rpm: root.rpm[1] ?? 0
                phase: root.phase2
            }
        }

        Rectangle {
            x: root.ox + 22
            y: 104
            width: 12
            height: 2
            radius: 1
            color: root.dark
        }

        Rectangle {
            x: root.ox + 98
            y: 104
            width: 12
            height: 2
            radius: 1
            color: root.dark
        }

        Label {
            cx: root.ox + 66
            base: 123
            text: "MACBOOK PRO 16 · M1 MAX"
        }

        Item {
            anchors.fill: parent
            visible: root.ac

            Stroke {
                path: M.power(root.ox + 12, 101)
                stroke: Theme.comment
                line: 2
            }

            Rectangle {
                x: root.ox + 9
                y: 99.2
                width: 3
                height: 3.6
                radius: 0.8
                color: root.soft
            }
        }

        Repeater {
            model: root.layout.monitors

            Item {
                id: monitor

                required property var modelData
                readonly property real cx: modelData.cx

                anchors.fill: parent

                Stroke {
                    path: M.cable(root.ox + 120, 100 + monitor.modelData.lane * 2, monitor.cx, monitor.modelData.lane)
                    stroke: Theme.purple
                    line: 2.2
                }

                // 104 wide, a 16:9 screen in a 3-unit bezel, the stand's
                // foot at y 95-98.
                Box {
                    bx: monitor.cx - 52
                    by: 16
                    bw: 104
                    bh: 65
                    br: 4
                    fill: root.glass
                    stroke: Theme.comment
                    line: 1.2
                }

                Screen {
                    sx: monitor.cx - 49
                    sy: 19
                    sw: 98
                    sh: 59
                }

                Rectangle {
                    x: monitor.cx - 5
                    y: 81
                    width: 10
                    height: 14
                    color: root.metalHigh
                }

                Box {
                    bx: monitor.cx - 20
                    by: 95
                    bw: 40
                    bh: 3
                    br: 1.5
                    fill: root.metal
                    stroke: Theme.comment
                    line: 0.8
                }

                Label {
                    cx: monitor.cx
                    base: 123
                    text: monitor.modelData.label
                    textFormat: Text.PlainText
                }
            }
        }
    }
}
