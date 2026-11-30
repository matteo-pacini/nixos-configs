// The MacBook Pro 16 drawing's library (quickshell/system/mbp16.js): which
// displays are drawn and where, the wisps' drift, and the paths.
// Run: node test-mbp16.js <directory holding mbp16.js>
const assert = require("node:assert/strict");
const path = require("node:path");
const M = require(path.join(path.resolve(process.argv[2]), "mbp16.js"));
let n = 0;
const t = (name, f) => {
    try {
        f();
    } catch (e) {
        console.error(`not ok: ${name}`);
        throw e;
    }
    n++;
};

t("no displays: the MacBook alone, centred", () => {
    assert.deepEqual(M.layout([]), { x: 130, monitors: [] });
    assert.deepEqual(M.layout(null), { x: 130, monitors: [] });
});

t("one display: the left slot", () => {
    assert.deepEqual(M.layout(["DP-1"]), { x: 10, monitors: [{ name: "DP-1", label: "DP-1", cx: 214, lane: 0 }] });
});

t("two displays, in the order given", () => {
    assert.deepEqual(M.layout(["DP-1", "DP-2"]).monitors, [
        { name: "DP-1", label: "DP-1", cx: 214, lane: 0 },
        { name: "DP-2", label: "DP-2", cx: 328, lane: 1 }
    ]);
});

t("more than two: two drawn, the rest counted on the second label", () => {
    const l = M.layout(["DP-1", "DP-2", "DP-3", "HDMI-A-1"]);
    assert.equal(l.monitors.length, 2);
    assert.equal(l.monitors[0].label, "DP-1");
    assert.equal(l.monitors[1].label, "DP-2 +2");
    assert.equal(M.layout(["DP-1", "DP-2", "DP-3"]).monitors[1].label, "DP-2 +1");
});

t("speed: rpm / 250, none for stopped or not read", () => {
    assert.equal(M.speed(2500), 10);
    assert.equal(M.speed(0), 0);
    assert.equal(M.speed(null), 0);
    assert.equal(M.speed(undefined), 0);
    assert.equal(M.speed(-1), 0);
    assert.equal(M.speed("2500"), 0);
});

t("drift: advances with rpm and wraps at the period", () => {
    assert.equal(M.drift(0, 2500, 0.05), 0.5);
    assert.equal(M.drift(6.8, 2500, 0.05), 6.8 + 0.5 - 7);
    assert.equal(M.drift(3, 0, 0.05), 3);
    assert.equal(M.drift(3, null, 0.05), 3);
});

t("a 20 Hz step stays under half a period at the fastest fan", () => {
    // 5776 rpm, fan 2's maximum as read on NightSprings.
    assert.ok(M.speed(5776) * 0.05 < M.PERIOD / 2);
});

t("dash offset: falls as the phase grows, so the dashes move along the path", () => {
    assert.equal(M.dashOffset(0), 7);
    assert.equal(M.dashOffset(2), 5);
    assert.equal(M.dashOffset(9), 5);
});

t("paths as on the options page", () => {
    assert.equal(M.wisp(40, 90), "M40 90C37 86 43 82 40 78C37 74 43 70 40 66");
    assert.equal(M.cable(130, 100, 214, 0), "M130 100C139 100 140 106 150 106L200 106C208 106 214 103 214 98");
    assert.equal(M.cable(130, 102, 328, 1), "M130 102C139 102 140 109.5 150 109.5L314 109.5C322 109.5 328 106.5 328 98");
    assert.equal(M.power(22, 101), "M22 101C14 101 13 109 0 109");
});

console.log(`ok: ${n} tests`);
