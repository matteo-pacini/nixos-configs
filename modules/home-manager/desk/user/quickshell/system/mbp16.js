// The MacBook Pro 16 drawing's decisions and paths (system/MachineMbp16.qml),
// in its 392 × 128 drawing units. No QML here, so the same file runs under
// node for the tests.

// A wisp's dash pattern, 3 on and 4 off, in drawing units: one period of its
// drift.
const PERIOD = 7;
// Where the two displays stand, by their centres.
const SLOTS = [214, 328];

// Where the MacBook stands and which displays are drawn. Up to two displays,
// in the order given; more add "+N" to the second's label. With none, the
// MacBook alone, centred.
function layout(displays) {
    const list = displays ?? [];
    return {
        x: list.length ? 10 : 130,
        monitors: list.slice(0, 2).map((name, i) => ({
                    name,
                    label: i === 1 && list.length > 2 ? `${name} +${list.length - 2}` : name,
                    cx: SLOTS[i],
                    lane: i
                }))
    };
}

// A fan's wisps drift at rpm / 250 drawing units a second; a fan stopped or
// not read draws none.
function speed(rpm) {
    return typeof rpm === "number" && rpm > 0 ? rpm / 250 : 0;
}

// The phase, in [0, PERIOD), `seconds` later.
function drift(phase, rpm, seconds) {
    return (phase + speed(rpm) * seconds) % PERIOD;
}

// A dash offset in drawing units that moves the dashes away from the path's
// start as the phase grows.
function dashOffset(phase) {
    return PERIOD - phase % PERIOD;
}

// One wisp rising 24 units from (x, y).
function wisp(x, y) {
    return `M${x} ${y}C${x - 3} ${y - 4} ${x + 3} ${y - 8} ${x} ${y - 12}C${x - 3} ${y - 16} ${x + 3} ${y - 20} ${x} ${y - 24}`;
}

// A cable from (x, y) along the desk, in its lane, up to the foot of the
// display centred on cx (the foot's bottom at y 98).
function cable(x, y, cx, lane) {
    const ly = 106 + lane * 3.5;
    return `M${x} ${y}C${x + 9} ${y} ${x + 10} ${ly} ${x + 20} ${ly}L${cx - 14} ${ly}C${cx - 6} ${ly} ${cx} ${ly - 3} ${cx} 98`;
}

// The charger cable from (x, y) off the drawing's left edge.
function power(x, y) {
    return `M${x} ${y}C${x - 8} ${y} ${x - 9} ${y + 8} 0 ${y + 8}`;
}

if (typeof module !== "undefined")
    module.exports = {
        PERIOD,
        layout,
        speed,
        drift,
        dashOffset,
        wisp,
        cable,
        power
    };
