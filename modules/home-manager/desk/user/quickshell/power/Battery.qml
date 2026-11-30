import QtQuick
import qs
import qs.common

// The drawn battery of the bar item and the panel: an outline, the charge
// filled from the left, a tick at the charge limit (dashed while it is
// lifted) and a bolt while charging. 28x14 at `size` 1.
Canvas {
    id: root

    property real size: 1
    // 0..1.
    property real fill: 0
    property color fillColor: Theme.foreground
    // 0..1, or below 0 for none.
    property real tick: -1
    property bool tickDashed: false
    property bool bolt: false

    readonly property color outline: Style.soft
    readonly property color tickColor: Theme.comment
    readonly property color boltColor: Theme.background

    width: Math.round(28 * size)
    height: Math.round(14 * size)

    onFillChanged: requestPaint()
    onFillColorChanged: requestPaint()
    onTickChanged: requestPaint()
    onTickDashedChanged: requestPaint()
    onBoltChanged: requestPaint()
    onOutlineChanged: requestPaint()
    onSizeChanged: requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.reset();
        ctx.scale(size, size);
        ctx.lineWidth = 1.5;
        ctx.strokeStyle = outline;
        ctx.beginPath();
        ctx.roundedRect(1, 0.75, 22, 12.5, 2.5, 2.5);
        ctx.stroke();
        ctx.fillStyle = outline;
        ctx.beginPath();
        ctx.roundedRect(23.5, 4.5, 2.5, 5, 1, 1);
        ctx.fill();
        const w = Math.max(0, Math.min(1, fill)) * 19;
        if (w > 0) {
            ctx.fillStyle = fillColor;
            ctx.beginPath();
            ctx.roundedRect(2.5, 2.25, w, 9.5, 1.2, 1.2);
            ctx.fill();
        }
        if (tick >= 0) {
            const x = 2.5 + tick * 19;
            ctx.strokeStyle = tickColor;
            ctx.setLineDash(tickDashed ? [2, 1.5] : []);
            ctx.beginPath();
            ctx.moveTo(x, 1);
            ctx.lineTo(x, 13);
            ctx.stroke();
            ctx.setLineDash([]);
        }
        if (bolt) {
            ctx.fillStyle = boltColor;
            ctx.strokeStyle = boltColor;
            ctx.lineWidth = 0.6;
            ctx.lineJoin = "round";
            ctx.beginPath();
            ctx.moveTo(13.5, 2.5);
            ctx.lineTo(9.5, 7.6);
            ctx.lineTo(12.4, 7.6);
            ctx.lineTo(11, 11.5);
            ctx.lineTo(15.5, 6.3);
            ctx.lineTo(12.6, 6.3);
            ctx.closePath();
            ctx.fill();
            ctx.stroke();
        }
    }
}
