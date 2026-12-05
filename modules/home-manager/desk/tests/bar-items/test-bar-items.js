// The bar's mouse rules and chords (quickshell/common/bar.js): what each
// button does on each panel item, the tooltip's lines, the cheat sheet's Bar
// group; each item's chord against its bind in hypr/bindings.lua, gated as the
// item is; Super+R bound once across the binds; and Bar.qml taking its clicks
// from the module, with no middle click.
// Run: node test-bar-items.js <directory holding bar.js> <bindings.lua>
//        <rescue.lua> <a host.lua> <Bar.qml>
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const [dir, bindingsPath, rescuePath, hostPath, barPath] = process.argv.slice(2);
const B = require(path.join(path.resolve(dir), "bar.js"));
const BINDINGS = fs.readFileSync(bindingsPath, "utf8");
const BINDS = [BINDINGS, fs.readFileSync(rescuePath, "utf8"), fs.readFileSync(hostPath, "utf8")];
const BAR = fs.readFileSync(barPath, "utf8");
let n = 0;
let failed = 0;
const t = (name, f) => {
    try {
        f();
        n++;
    } catch (e) {
        failed++;
        console.error(`not ok: ${name}\n${e.message}`);
    }
};

const PANEL_ITEMS = ["calendar", "recording", "weather", "tokens", "fleet", "office", "system", "power", "bluetooth", "tailscale", "network", "audio"];
const QUICK = ["audio", "bluetooth", "recording", "office"];
// The Lua condition each item's bind sits under, as Bar.qml gates the item
// (Host.panels.<name>, Host.power); null: bound on every host.
const GATES = {
    calendar: "panels.calendar",
    recording: "panels.recording",
    weather: "panels.weather",
    tokens: null,
    fleet: null,
    office: "panels.office",
    system: "panels.system",
    power: "host.power",
    bluetooth: null,
    tailscale: null,
    network: null,
    audio: "panels.audio",
};

t("the module lists exactly the panel items", () => {
    assert.deepEqual(Object.keys(B.ITEMS).sort(), [...PANEL_ITEMS].sort());
});

t("left click opens the item's panel on every item", () => {
    for (const id of PANEL_ITEMS)
        assert.equal(B.action(id, B.LEFT), "panel", id);
});

t("right click is the quick action on Audio, Bluetooth, Recording and Office only", () => {
    for (const id of PANEL_ITEMS)
        assert.equal(B.action(id, B.RIGHT), QUICK.includes(id) ? "quick" : "none", id);
});

t("middle click does nothing anywhere, Audio included", () => {
    for (const id of PANEL_ITEMS)
        assert.equal(B.action(id, B.MIDDLE), "none", id);
    assert.equal(B.buttons("audio") & B.MIDDLE, 0);
});

t("an unknown item or button does nothing", () => {
    assert.equal(B.action("launcher", B.LEFT), "none");
    assert.equal(B.action("audio", 8), "none");
});

t("the accepted buttons are the ones that act", () => {
    assert.equal(B.buttons("weather"), B.LEFT);
    assert.equal(B.buttons("audio"), B.LEFT | B.RIGHT);
    assert.equal(B.buttons("office"), B.LEFT | B.RIGHT);
    assert.equal(B.buttons("nothing"), 0);
});

t("Qt's button values", () => {
    assert.deepEqual([B.LEFT, B.RIGHT, B.MIDDLE], [1, 2, 4]);
});

t("the tooltip lines: one per mouse action the item has", () => {
    assert.deepEqual(B.hints("audio"), [["Left click", "panel"], ["Right click", "mute"], ["Wheel", "volume"]]);
    assert.deepEqual(B.hints("bluetooth"), [["Left click", "panel"], ["Right click", "Bluetooth on/off"]]);
    assert.deepEqual(B.hints("recording"), [["Left click", "panel"], ["Right click", "buffer on/off"]]);
    assert.deepEqual(B.hints("office"), [["Left click", "panel"], ["Right click", "light on/off"]]);
    assert.deepEqual(B.hints("weather"), [["Left click", "panel"]]);
    assert.deepEqual(B.hints("calendar"), [["Left click", "calendar"]]);
    assert.deepEqual(B.hints("nothing"), []);
});

t("chord text joins the keys with +", () => {
    assert.equal(B.chordText("system"), "Super+Y");
    assert.equal(B.chordText("recording"), "Super+R");
    assert.equal(B.chordText("nothing"), "");
});

t("the cheat sheet's Bar group: three host-neutral rows", () => {
    assert.equal(B.CHEATSHEET.name, "Bar");
    assert.deepEqual(B.CHEATSHEET.rows.map(r => r.keys), [["Left click"], ["Right click"], ["Wheel"]]);
    for (const row of B.CHEATSHEET.rows) {
        assert.ok(row.text.length > 0);
        for (const id of PANEL_ITEMS)
            assert.ok(!row.text.includes(B.ITEMS[id].name), `${row.text} names ${B.ITEMS[id].name}`);
    }
});

// The bind line for `keys` (as in bindings.lua, "SUPER + A") that runs `cmd`.
const bindLine = (keys, cmd) => {
    const lines = BINDINGS.split("\n");
    const at = lines.findIndex(l => l.includes(`"${keys}"`) && l.includes(cmd));
    return at < 0 ? null : { lines, at };
};
// The condition of the `if … then` block a line sits in; null at top level.
const gate = ({ lines, at }) => {
    if (!/^\s/.test(lines[at]))
        return null;
    for (let i = at - 1; i >= 0; i--)
        if (!/^\s/.test(lines[i]) && lines[i] !== "")
            return lines[i].match(/^if (.+) then$/)?.[1] ?? `(not an if: ${lines[i]})`;
    return null;
};
const luaKeys = chord => chord.map(k => k.toUpperCase()).join(" + ");

t("every item's chord is its bind, toggling its IPC target", () => {
    for (const id of PANEL_ITEMS) {
        const item = B.ITEMS[id];
        assert.ok(bindLine(luaKeys(item.chord), `qs ipc call ${item.ipc} toggle`), `${id}: no ${luaKeys(item.chord)} running qs ipc call ${item.ipc} toggle`);
    }
});

t("each chord's bind is gated as its bar item", () => {
    for (const id of PANEL_ITEMS) {
        const item = B.ITEMS[id];
        assert.equal(gate(bindLine(luaKeys(item.chord), `qs ipc call ${item.ipc} toggle`)), GATES[id], id);
    }
});

t("Recording's chord is Super+R, in Session after Weather", () => {
    assert.deepEqual(B.ITEMS.recording.chord, ["Super", "R"]);
    const lines = BINDINGS.split("\n");
    const rec = lines.findIndex(l => l.includes('"SUPER + R"'));
    const weather = lines.findIndex(l => l.includes("qs ipc call weather toggle"));
    assert.ok(rec > weather, "Super+R comes after Weather");
    assert.match(lines[rec], /bind\("Session", "SUPER \+ R", "Recording"/);
});

t("nothing else binds Super+R", () => {
    const count = BINDS.reduce((k, text) => k + (text.match(/"SUPER \+ R"/g) ?? []).length, 0);
    assert.equal(count, 1);
});

t("no two items share a chord", () => {
    const chords = PANEL_ITEMS.map(id => B.chordText(id));
    assert.equal(new Set(chords).size, chords.length);
});

t("Bar.qml takes its clicks from bar.js and has no middle click", () => {
    assert.ok(BAR.includes('import "common/bar.js" as BarItems'), "no import of common/bar.js");
    assert.ok(!BAR.includes("MiddleButton"), "a MiddleButton");
    assert.ok(!BAR.includes("audio-output-cycle"), "runs audio-output-cycle");
});

t("Bar.qml routes every panel item's clicks through the module", () => {
    for (const id of PANEL_ITEMS) {
        assert.ok(BAR.includes(`acceptedButtons: BarItems.buttons("${id}")`), `${id}: acceptedButtons`);
        assert.ok(BAR.includes(`bar.click("${id}", mouse.button)`), `${id}: onClicked`);
    }
});

if (failed > 0) {
    console.error(`${failed} of ${n + failed} bar item tests failed`);
    process.exit(1);
}
console.log(`ok ${n} bar item tests`);
