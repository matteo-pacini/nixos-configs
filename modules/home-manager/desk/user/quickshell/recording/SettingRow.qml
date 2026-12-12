import QtQuick
import qs
import qs.common

// A setting of the Settings page: its choices as pills, the current one
// marked, each with its sub-label; all dimmed while it cannot change.
// Its warning shows whether it is selected or not.
Rectangle {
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

                        Text {
                            color: Theme.comment
                            font.family: Theme.fontMono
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

        Text {
            font.family: Theme.fontMono
            font.pixelSize: 11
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
