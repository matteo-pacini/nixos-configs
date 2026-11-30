// The bar's workspaces per monitor (quickshell/common/workspaces.js) against
// workspace maps shaped like host.json's: one by connector, one by
// description with a built-in panel. The descriptions are invented.
// Run: node test-workspaces.js <directory holding workspaces.js>
const assert = require("node:assert/strict");
const path = require("node:path");
const W = require(path.join(path.resolve(process.argv[2]), "workspaces.js"));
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

const byConnector = { "DP-1": [1, 2, 3, 4, 5], "DP-2": [6, 7, 8, 9, 10] };
const byDescription = {
    "desc:Maker One Wide 27 #AB12": [1, 2, 3, 4, 5],
    "desc:Maker Two Office 27": [6, 7, 8, 9, 10],
};

t("by connector: each monitor its own, whatever its description", () => {
    assert.deepEqual(W.own(byConnector, "DP-1", "Maker Two Office 27 SN9", ""), [1, 2, 3, 4, 5]);
    assert.deepEqual(W.own(byConnector, "DP-2", "", ""), [6, 7, 8, 9, 10]);
});

t("by connector: an unnamed monitor gets none", () => {
    assert.deepEqual(W.own(byConnector, "HDMI-A-1", "Maker One Wide 27 #AB12", ""), []);
});

t("by description: the key's text starts the description, on any connector", () => {
    assert.deepEqual(W.own(byDescription, "DP-2", "Maker One Wide 27 #AB12", ""), [1, 2, 3, 4, 5]);
    assert.deepEqual(W.own(byDescription, "DP-1", "Maker Two Office 27 SN9", ""), [6, 7, 8, 9, 10]);
});

t("by description: a description that only contains the text is no match", () => {
    assert.deepEqual(W.own(byDescription, "DP-1", "Other Maker One Wide 27 #AB12", ""), []);
});

t("by description: no description yet gives none", () => {
    assert.deepEqual(W.own(byDescription, "DP-1", "", ""), []);
    assert.deepEqual(W.own(byDescription, "DP-1", undefined, ""), []);
});

t("a connector key wins over a description key", () => {
    const map = { "desc:Maker One": [1], "DP-1": [2] };
    assert.deepEqual(W.own(map, "DP-1", "Maker One Wide", ""), [2]);
});

t("an empty desc: key matches nothing", () => {
    assert.deepEqual(W.own({ "desc: ": [1] }, "DP-1", "Maker", ""), []);
});

t("the built-in panel shows every workspace in the map, sorted, once", () => {
    assert.deepEqual(W.own(byDescription, "eDP-1", "Maker Panel 1", "eDP-1"), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    assert.deepEqual(W.own({ a: [3, 1], b: [1, 2] }, "eDP-1", "", "eDP-1"), [1, 2, 3]);
});

t("no built-in panel on the host: eDP-1 is an ordinary monitor", () => {
    assert.deepEqual(W.own(byConnector, "eDP-1", "", ""), []);
    assert.deepEqual(W.own(byConnector, "eDP-1", "", undefined), []);
});

t("another monitor on a host with a built-in panel keeps its own", () => {
    assert.deepEqual(W.own(byDescription, "DP-1", "Maker One Wide 27 #AB12", "eDP-1"), [1, 2, 3, 4, 5]);
});

console.log(`ok ${n} bar workspace tests`);
