import QtQuick
import qs

// A keycap with `text` on it, as the cheat sheet draws keys: the border
// colour shows 1 px round the fill and 2 px under it.
Rectangle {
    id: root

    property string text

    width: cap.implicitWidth + 14
    height: cap.implicitHeight + 5
    radius: 5
    color: Theme.currentLine

    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        anchors.bottomMargin: 2
        radius: 4
        color: Qt.tint(Theme.background, Qt.rgba(Theme.currentLine.r, Theme.currentLine.g, Theme.currentLine.b, 0.45))
    }

    Text {
        id: cap

        x: 7
        y: 2
        text: root.text
        color: Theme.foreground
        font.family: Theme.fontMono
        font.pixelSize: 11
        font.weight: Font.Medium
    }
}
