// The recording panel's library (quickshell/recording/recording.js) against
// hand-written replay.json and gamemode.json files in fixtures/ (invented
// windows and times), and its chords against the recorder binds in
// hypr/bindings.lua.
// Run: node test-recording-panel.js <directory holding recording.js> <bindings.lua>
process.env.TZ = "UTC";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const R = require(path.join(path.resolve(process.argv[2]), "recording.js"));
const BINDINGS = fs.readFileSync(process.argv[3], "utf8");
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

const NOW = 1764880300;
const text = name => fs.readFileSync(path.join(__dirname, "fixtures", name + ".json"), "utf8");
const replay = name => R.read(text(name));
const MONITORS = [
    { name: "DP-1", width: 2560, height: 1440, refresh: 143.998, disabled: false },
    { name: "DP-2", width: 2560, height: 1440, refresh: 59.951, disabled: false },
    { name: "HDMI-A-1", width: 1920, height: 1080, refresh: 60, disabled: true }
];
const WINDOWS = [
    { address: "0x55d0c0ffee10", class: "steam_app_1234", title: "Some Game", monitor: "DP-1", fullscreen: true, mapped: true, hidden: false, width: 2560, height: 1440, pid: 4242, focus: 0 },
    { address: "0x55d0c0ffee20", class: "firefox", title: "Patch notes — Mozilla Firefox", monitor: "DP-2", fullscreen: false, mapped: true, hidden: false, width: 1800, height: 1300, pid: 3500, focus: 1 },
    { address: "", class: "half-known", title: "no address yet", monitor: "DP-2", fullscreen: false, mapped: true, hidden: false, width: 500, height: 400, pid: 3600, focus: 2 }
];
// host.json's folder, not the fixtures' replay.json one, so a test passes
// only when the folder comes from host.json.
const DIR = "/srv/clips";
const OPEN = { kind: "open", ui: R.initialUi(), command: ["uwsm", "app", "--", "xdg-open", DIR] };
const input = (r, extra) => Object.assign({ replay: r, gamemode: { active: false, since: null }, monitors: MONITORS, windows: WINDOWS, locked: null, directory: DIR, now: NOW }, extra || {});
const view = (r, ui, extra) => R.view(input(r, extra), ui || R.initialUi());
const strips = v => v.strips.map(s => [s.tone, s.parts.map(p => p.text).join("")]);
const head = v => `${v.header.word} · ${v.header.meta}`;
const hints = v => v.hints.map(h => h.join(" ")).join(" | ");
const rowById = (v, id) => v.groups.flatMap(g => g.rows).find(r => r.id === id);

t("service down: a missing or broken file is the daemon not running", () => {
    assert.equal(R.read(""), null);
    assert.equal(R.read("{"), null);
    assert.equal(R.read('{"state":"recording"}'), null);
    const v = view(null);
    assert.equal(v.state, "down");
    assert.deepEqual(v.header, { word: "off", colour: "dim", meta: "recorder not running" });
    assert.deepEqual(strips(v), [["orange", "The recorder is not running (desk-replay.service): nothing here can start or save until it is."]]);
    assert.equal(v.well, null);
    assert.deepEqual(v.nix, []);
    assert.deepEqual(v.groups.map(g => [g.title, g.note]), [["CAPTURE", ""]]);
    assert.equal(hints(v), "↑↓ select | O clips in Files | Esc close");
    assert.deepEqual(R.bar(null, false), { look: "down", colour: "dim" });
    for (const k of ["B", "S", "Enter"])
        assert.deepEqual(R.decide(v, R.initialUi(), k, false), { kind: "say", ui: R.initialUi(), text: "The recorder is not running (desk-replay.service)." });
    // The folder is host.json's: it opens with the recorder down too.
    assert.deepEqual(R.decide(v, R.initialUi(), "O", false), OPEN);
});

t("off outside gamemode: why, the last target, B goes to the picker", () => {
    const v = view(replay("off"));
    assert.equal(head(v), "off · ");
    assert.deepEqual(strips(v), [["dim", "Off. The next game in gamemode turns it on by itself, on its window; B or Enter on a target below starts it now."]]);
    assert.equal(v.well, null);
    assert.deepEqual(v.shortcuts.map(s => [s.label, s.keys.join("+"), s.dim]), [
        ["Turn the replay buffer on", "Super+Ctrl+R", false],
        ["Save the last 120 s", "Super+Alt+S", true]
    ]);
    assert.deepEqual(v.nix, [{ label: "Replay length 120 s", file: "" }, { label: "Clips in /srv/clips", file: "" }]);
    assert.deepEqual(R.bar(replay("off"), false), { look: "off", colour: "dim" });
    assert.deepEqual(R.bar(replay("off"), true), { look: "off", colour: "purple" });
    const d = R.decide(v, R.initialUi(), "B", false);
    assert.equal(d.kind, "ui");
    assert.deepEqual(d.ui, { selected: "monitor:DP-1", picking: true });
    const p = view(replay("off"), d.ui);
    assert.deepEqual(strips(p), [["purple", "Choose what to record: Enter starts the replay buffer on it."]]);
    assert.equal(hints(p), "↑↓ select | Enter record this | B buffer on | O clips in Files | Esc close");
});

t("the last target and why it stopped", () => {
    assert.equal(head(view(replay("window-closed"))), "off · window closed · last window: steam_app_1234");
    assert.deepEqual(strips(view(replay("window-closed")))[0], ["dim", "Stopped at 20:31: Some Game closed"]);
    const f = view(replay("failed"));
    assert.deepEqual(f.header, { word: "off", colour: "orange", meta: "failed · last monitor: DP-1" });
    assert.deepEqual(strips(f).slice(0, 2), [
        ["red", "20:31 Could not start recording DP-1: monitor not found."],
        ["dim", "Stopped at 20:31: gpu-screen-recorder exited with status 51"]
    ]);
    assert.deepEqual(R.bar(replay("failed"), false), { look: "attention", colour: "orange" });
});

t("off until next game", () => {
    const r = replay("off-until-next-game");
    const v = view(r);
    assert.deepEqual(v.header, { word: "off until next game", colour: "orange", meta: "last window: steam_app_1234" });
    assert.deepEqual(strips(v), [["orange", "Turned off during this game. The next game turns it on by itself; B turns it on now, on the game's window."]]);
    assert.deepEqual(R.decide(v, R.initialUi(), "B", false).command, ["desk-replay", "start", "game"]);
    assert.equal(R.decide(v, R.initialUi(), "S", false).text, "Nothing to save: the replay buffer is off.");
});

t("off during gamemode without the file's flag, and gamemode.json when the daemon is down", () => {
    const r = Object.assign(replay("off"), { gamemode: true });
    assert.deepEqual(strips(view(r)), [["dim", "Off. B starts it on the game's window."]]);
    assert.deepEqual(R.readGamemode(text("gamemode-active")), { active: true, since: 1764880200 });
    assert.deepEqual(R.readGamemode(""), { active: false, since: null });
    assert.deepEqual(R.readGamemode('{"active":false,"since":null}'), { active: false, since: null });
    assert.equal(view(null, null, { gamemode: R.readGamemode(text("gamemode-active")) }).gamemode, true);
});

t("waiting for the game's window", () => {
    const v = view(replay("waiting"));
    assert.deepEqual(v.header, { word: "waiting", colour: "yellow", meta: "started with gamemode · for the game's window" });
    assert.deepEqual(strips(v), [["yellow", "gamemode is on: recording starts when the game's window appears."]]);
    assert.deepEqual(v.well, { left: "buffer —", right: "length 120 s", fill: -1, lines: [] });
    assert.deepEqual(R.bar(replay("waiting"), false), { look: "waiting", colour: "yellow" });
    assert.deepEqual(R.decide(v, R.initialUi(), "B", false).command, ["desk-replay", "stop"]);
    assert.equal(R.decide(v, R.initialUi(), "S", false).text, "Nothing to save yet: the game's window has not appeared.");
    // Nothing is held yet, so a new target costs nothing.
    assert.deepEqual(rowById(v, "monitor:DP-1").keys, [{ key: "Enter", label: "record this instead" }]);
});

t("armed by gamemode on the game's window: state line, well, portal warning", () => {
    const r = replay("armed");
    const v = view(r);
    assert.equal(head(v), "on · started with gamemode · window: steam_app_1234");
    assert.deepEqual(strips(v), [["orange", "Window capture through the portal: DP-1 has no direct scanout while this runs. If the window closes, the buffer stops."]]);
    assert.deepEqual(v.well, { left: "buffer 87 of 120 s", right: "", fill: 87 / 120, lines: ["capture portal · DP-1 · fullscreen"] });
    assert.equal(v.shortcuts[0].label, "Turn the replay buffer off");
    assert.deepEqual(v.shortcuts[1], { label: "Save the last 87 s", keys: ["Super", "Alt", "S"], dim: false });
    assert.equal(view(r, null, { now: NOW + 600 }).well.left, "buffer 120 of 120 s");
    assert.equal(view(r, null, { now: NOW + 600 }).well.fill, 1);
    assert.deepEqual(R.bar(r, false), { look: "on", colour: "green" });
    assert.deepEqual(v.groups.map(g => [g.title, g.note]), [["CAPTURE", "chosen by gamemode"]]);
    assert.equal(hints(v), "↑↓ select | Enter record this instead | B buffer off | S save | O clips in Files | Esc close");
    assert.deepEqual(R.decide(v, R.initialUi(), "S", false).command, ["desk-replay", "save"]);
});

t("saved during this buffer: the green strip names the clip", () => {
    assert.deepEqual(strips(view(replay("saved")))[0], ["green", "saved Replay_2026-12-04_21-44-55.mkv"]);
    // A save from before this buffer started is not this buffer's.
    assert.equal(strips(view(replay("armed"))).some(s => s[0] === "green"), false);
});

t("saving: cyan, kept while the panel is open", () => {
    const r = replay("saving");
    const v = view(r);
    assert.deepEqual(v.header.word, "saving");
    assert.deepEqual(v.header.colour, "cyan");
    assert.deepEqual(strips(v)[0], ["cyan", "Saving the replay…"]);
    assert.deepEqual(R.bar(r, true), { look: "saving", colour: "cyan" });
    assert.equal(R.decide(v, R.initialUi(), "S", false).text, "Already saving.");
    assert.equal(hints(v), "↑↓ select | Enter record this instead | B buffer off | O clips in Files | Esc close");
});

t("started by hand on a monitor", () => {
    const v = view(replay("manual-monitor"));
    assert.equal(head(v), "on · started by hand · monitor: DP-2");
    assert.deepEqual(strips(v), []);
    assert.deepEqual(v.well.lines, ["capture KMS DP-2"]);
    assert.equal(v.groups[0].note, "B stops");
});

t("blinks: on each new save, never on the first reading", () => {
    assert.equal(R.blinks(undefined, 3), false);
    assert.equal(R.blinks(undefined, null), false);
    assert.equal(R.blinks(3, 3), false);
    assert.equal(R.blinks(3, 4), true);
    assert.equal(R.blinks(null, 1), true);
    assert.equal(R.blinks(4, null), false);
    assert.equal(R.seq(replay("armed")), 3);
    assert.equal(R.seq(replay("saved")), 4);
    assert.equal(R.seq(null), null);
});

t("picker rows: monitors through KMS, windows through the portal, from Hyprland's lists", () => {
    const v = view(replay("off"));
    const rows = v.groups[0].rows;
    assert.deepEqual(rows.map(r => [r.id, r.name, r.chip.label, r.line]), [
        ["monitor:DP-1", "DP-1", "KMS", "2560×1440 @ 144 Hz · keeps direct scanout"],
        ["monitor:DP-2", "DP-2", "KMS", "2560×1440 @ 60 Hz · keeps direct scanout"],
        ["window:0x55d0c0ffee10", "steam_app_1234", "portal", "Some Game · DP-1 · fullscreen"],
        ["window:0x55d0c0ffee20", "firefox", "portal", "Patch notes — Mozilla Firefox · DP-2"]
    ]);
    assert.equal(rows[0].selected, true);
    assert.deepEqual(rows[0].keys, [{ key: "Enter", label: "record this" }]);
    assert.deepEqual(R.decide(v, R.initialUi(), "Enter", false), { kind: "run", ui: { selected: "", picking: false }, command: ["desk-replay", "start", "monitor:DP-1"] });
    const w = view(replay("off"), { selected: "window:0x55d0c0ffee20", picking: true });
    assert.equal(rowById(w, "window:0x55d0c0ffee20").warn, "Through the portal: DP-2 has no direct scanout while it records.");
    assert.equal(rowById(w, "window:0x55d0c0ffee10").warn, "");
    const d = R.decide(w, w, "Enter", false);
    assert.deepEqual(d.command, ["desk-replay", "start", "window:0x55d0c0ffee20"]);
    assert.equal(d.ui.picking, false);
});

t("picker windows: only real ones, one per game, class and title, from hyprctl's clients", () => {
    // Invented windows in the shape of `hyprctl clients -j` (only the fields
    // windowOf reads), with the helper windows Steam and Proton leave around.
    const ids = { 0: "DP-1", 1: "DP-2" };
    const windows = JSON.parse(text("clients")).map(c => R.windowOf(c, { address: c.address, title: c.title, monitor: ids[c.monitor] ?? "", appId: "" }));
    const v = view(replay("off"), null, { windows });
    assert.deepEqual(v.groups[0].rows.map(r => [r.id, r.name, r.line]), [
        ["monitor:DP-1", "DP-1", "2560×1440 @ 144 Hz · keeps direct scanout"],
        ["monitor:DP-2", "DP-2", "2560×1440 @ 60 Hz · keeps direct scanout"],
        ["window:0x55d0c0ff0001", "steam_app_1234", "Some Game · DP-1 · fullscreen"],
        ["window:0x55d0c0ff0006", "steam", "Steam · DP-2"],
        ["window:0x55d0c0ff000d", "firefox", "Patch notes — Mozilla Firefox · DP-2"],
        ["window:0x55d0c0ff0010", "steam_app_99", "Other Game · DP-2"],
        ["window:0x55d0c0ff0012", "firefox", "Release notes — Mozilla Firefox · DP-2"],
        ["window:0x55d0c0ff0013", "Map Editor", "DP-2"]
    ]);
    assert.ok(v.groups[0].rows.every(r => !/^0x/.test(r.name)));
    // No Hyprland object yet (a window Quickshell has only from an event):
    // nothing known about it, so it is not listed.
    assert.equal(R.windowOf(undefined, { address: "0x1", title: "x", monitor: "DP-1", appId: "x" }).mapped, false);
});

t("picker while recording: the current target is marked; another restarts gsr there", () => {
    const r = replay("armed");
    const v = view(r, { selected: "window:0x55d0c0ffee10", picking: false });
    const cur = rowById(v, "window:0x55d0c0ffee10");
    assert.equal(cur.current, true);
    assert.deepEqual(cur.chip, { label: "recording", colour: "purple" });
    assert.deepEqual(cur.keys, []);
    assert.equal(R.decide(v, v, "Enter", false).text, "Already recording steam_app_1234.");
    const o = view(r, { selected: "monitor:DP-1", picking: false });
    assert.deepEqual(rowById(o, "monitor:DP-1").keys, [{ key: "Enter", label: "record this instead (drops the buffer)" }]);
    assert.deepEqual(R.decide(o, o, "Enter", false).command, ["desk-replay", "start", "monitor:DP-1"]);
    const down = view(null, { selected: "monitor:DP-1", picking: false });
    assert.deepEqual(rowById(down, "monitor:DP-1").keys, []);
});

t("O opens host.json's clips folder in Files, in every state, once per press", () => {
    for (const r of [null, replay("off"), replay("waiting"), replay("armed"), replay("saving")]) {
        const v = view(r);
        assert.deepEqual(v.groups.map(g => g.title), ["CAPTURE"]);
        assert.equal(v.rows.every(row => row.kind !== "clip"), true);
        assert.match(hints(v), /\| O clips in Files \| Esc close$/);
        assert.deepEqual(R.decide(v, R.initialUi(), "O", false), OPEN);
        assert.equal(R.decide(v, R.initialUi(), "O", true).kind, "none");
    }
    // Without a folder in host.json (a file from before it had one): no hint,
    // and O does nothing.
    const bare = view(replay("off"), null, { directory: "" });
    assert.equal(hints(bare), "↑↓ select | Enter record this | B buffer on | Esc close");
    assert.equal(R.decide(bare, R.initialUi(), "O", false).kind, "none");
});

t("navigation: moves repeat, other keys act once", () => {
    const v = view(replay("off"));
    const ui = R.initialUi();
    assert.equal(R.decide(v, ui, "Down", false).ui.selected, "monitor:DP-2");
    assert.equal(R.decide(v, ui, "J", true).ui.selected, "monitor:DP-2");
    assert.equal(R.decide(v, ui, "Up", false).ui.selected, "monitor:DP-1");
    assert.equal(R.decide(v, ui, "End", false).ui.selected, "window:0x55d0c0ffee20");
    assert.equal(R.decide(v, { selected: "window:0x55d0c0ffee10", picking: false }, "Home", false).ui.selected, "monitor:DP-1");
    assert.equal(R.decide(v, ui, "B", true).kind, "none");
    assert.equal(R.decide(v, ui, "Enter", true).kind, "none");
    assert.equal(R.decide(v, ui, "Esc", false).kind, "close");
    // A selection whose row went falls back to the first.
    assert.equal(view(replay("off"), { selected: "window:0xgone", picking: false }).selected, "monitor:DP-1");
});

t("Nix rows from locked.json win over replay.json's values", () => {
    const locked = [{ label: "Replay length 90 s", file: "hosts/BrightFalls/users/matteo/desk.nix" }];
    assert.deepEqual(view(replay("off"), null, { locked }).nix, locked);
});

t("the chords are the binds in bindings.lua", () => {
    const keys = chord => chord.map(k => k.toUpperCase()).join(" + ");
    assert.match(BINDINGS, new RegExp(`"${keys(R.CHORDS.toggle).replace(/\+/g, "\\+")}"[^\\n]*desk-replay toggle`));
    assert.match(BINDINGS, new RegExp(`"${keys(R.CHORDS.save).replace(/\+/g, "\\+")}"[^\\n]*desk-replay save`));
});

console.log(`ok: ${n} recording-panel tests`);
