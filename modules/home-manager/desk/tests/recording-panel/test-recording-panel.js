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
    // No settings known in this shell yet: no Settings page to turn to.
    assert.equal(v.settings, null);
    assert.equal(hints(v), "↑↓ select | O clips in Files | Esc close");
    assert.deepEqual(R.bar(null, false), { look: "down", colour: "dim" });
    for (const k of ["B", "S", "Enter", "E"])
        assert.deepEqual(R.decide(v, R.initialUi(), k, false), { kind: "say", ui: R.initialUi(), text: "The recorder is not running (desk-replay.service)." });
    // The folder is host.json's: it opens with the recorder down too.
    assert.deepEqual(R.decide(v, R.initialUi(), "O", false), OPEN);
});

t("off outside gamemode: why, the last target, B goes to the picker", () => {
    const v = view(replay("off"));
    assert.equal(head(v), "off · ");
    assert.deepEqual(strips(v), [["dim", "Off. The next game in gamemode turns it on by itself, on its window; B or Enter on a target below starts it now."]]);
    assert.deepEqual(v.well, { left: "buffer —", right: "length 2 min", fill: -1, lines: ["HEVC · CBR 40 Mb/s · mkv · system audio"] });
    assert.deepEqual(v.shortcuts.map(s => [s.label, s.keys.join("+"), s.dim]), [
        ["Turn the replay buffer on", "Super+Ctrl+R", false],
        ["Save the last 2:00", "Super+Alt+S", true]
    ]);
    // Without locked.json, the folder from host.json.
    assert.deepEqual(v.nix, [{ label: "Clips in /srv/clips", file: "" }]);
    assert.deepEqual(R.bar(replay("off"), false), { look: "off", colour: "dim" });
    assert.deepEqual(R.bar(replay("off"), true), { look: "off", colour: "purple" });
    const d = R.decide(v, R.initialUi(), "B", false);
    assert.equal(d.kind, "ui");
    assert.deepEqual(d.ui, { selected: "monitor:DP-1", picking: true, page: "main", setting: "" });
    const p = view(replay("off"), d.ui);
    assert.deepEqual(strips(p), [["purple", "Choose what to record: Enter starts the replay buffer on it."]]);
    assert.equal(hints(p), "↑↓ select | Enter record this | B buffer on | E settings | O clips in Files | Esc close");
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
    assert.deepEqual(v.well, { left: "buffer —", right: "length 2 min", fill: -1, lines: ["HEVC · CBR 40 Mb/s · mkv · system audio"] });
    assert.equal(v.shortcuts[1].label, "Save the last 2:00");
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
    assert.deepEqual(v.well, { left: "buffer 1:27 of 2:00", right: "", fill: 87 / 120, lines: ["capture portal · DP-1 · fullscreen", "HEVC · CBR 40 Mb/s · mkv · system audio"] });
    assert.equal(v.shortcuts[0].label, "Turn the replay buffer off");
    assert.deepEqual(v.shortcuts[1], { label: "Save the last 1:27", keys: ["Super", "Alt", "S"], dim: false });
    assert.equal(view(r, null, { now: NOW + 600 }).well.left, "buffer 2:00 of 2:00");
    assert.equal(view(r, null, { now: NOW + 600 }).well.fill, 1);
    assert.deepEqual(R.bar(r, false), { look: "on", colour: "green" });
    assert.deepEqual(v.groups.map(g => [g.title, g.note]), [["CAPTURE", "chosen by gamemode"]]);
    assert.equal(hints(v), "↑↓ select | Enter record this instead | B buffer off | S save | E settings | O clips in Files | Esc close");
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
    assert.equal(hints(v), "↑↓ select | Enter record this instead | B buffer off | E settings | O clips in Files | Esc close");
});

t("started by hand on a monitor", () => {
    const v = view(replay("manual-monitor"));
    assert.equal(head(v), "on · started by hand · monitor: DP-2");
    assert.deepEqual(strips(v), []);
    assert.deepEqual(v.well.lines, ["capture KMS DP-2", "HEVC · CBR 40 Mb/s · mkv · system audio"]);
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
    assert.deepEqual(R.decide(v, R.initialUi(), "Enter", false), { kind: "run", ui: R.initialUi(), command: ["desk-replay", "start", "monitor:DP-1"] });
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
    assert.equal(hints(bare), "↑↓ select | Enter record this | B buffer on | E settings | Esc close");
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

// A copy of a fixture's reading with some fields replaced; `settings` and
// `choices` are merged into the fixture's.
const tweak = (name, fields) => {
    const r = replay(name);
    return Object.assign(r, fields, {
        settings: Object.assign({}, r.settings, fields.settings),
        choices: Object.assign({}, r.choices, fields.choices)
    });
};
const MEMORY = { rss: 2.3e9, available: 16.4e9 };
const SETTINGS = Object.assign(R.initialUi(), { page: "settings", setting: "length" });
const page = (r, ui, extra) => view(r, Object.assign({}, SETTINGS, ui), Object.assign({ memory: MEMORY }, extra));
const rowsOf = v => v.settings.groups.flatMap(g => g.rows);
const settingRow = (v, key) => rowsOf(v).find(r => r.key === key);
const chips = row => row.chips.map(c => (c.on ? "*" : "") + c.label + (c.sub ? ` (${c.sub})` : ""));
const ram = v => v.settings.ram.map(p => p.strong ? `[${p.text}]` : p.text).join("");
const set = (v, key, ui) => R.decide(v, Object.assign({}, SETTINGS, ui), key, false);

t("read: the settings, their choices, the KMS monitors and gsr's pid", () => {
    const r = replay("armed");
    assert.deepEqual(r.settings, { length: 120, codec: "hevc", rate: "cbr", kbps: 40000, quality: "very_high", container: "mkv", microphone: false });
    assert.deepEqual(r.choices.codec, ["h264", "hevc", "hevc_10bit"]);
    assert.equal(r.encodersListed, true);
    assert.deepEqual(r.kmsMonitors, ["DP-1", "DP-2"]);
    assert.equal(r.bufferSeconds, 600);
    assert.equal(r.pid, 7340);
    assert.equal(r.capture, "portal");
    assert.equal(replay("manual-monitor").capture, "kms");
    assert.equal(replay("off").pid, null);
    assert.equal(replay("off").capture, null);
    const odd = R.read(JSON.stringify({ state: "off", settings: { length: 120 }, choices: { codec: ["hevc", 3], length: "x" }, encodersListed: false }));
    assert.equal(odd.settings, null);
    assert.deepEqual(odd.choices.codec, ["hevc"]);
    assert.deepEqual(odd.choices.length, []);
    assert.equal(odd.encodersListed, false);
    assert.equal(odd.kmsMonitors, null);
    assert.equal(odd.pid, null);
    assert.equal(R.read(JSON.stringify({ state: "on", capture: "dmabuf" })).capture, null);
});

t("times read m:ss: the well, held up to the length, and the save shortcut", () => {
    const r = tweak("armed", { settings: { length: 600 } });
    assert.equal(view(r, null, { now: 1764880213 + 432 }).well.left, "buffer 7:12 of 10:00");
    assert.equal(view(r, null, { now: 1764880213 + 432 }).shortcuts[1].label, "Save the last 7:12");
    assert.equal(view(r, null, { now: 1764880213 + 9 }).well.left, "buffer 0:09 of 10:00");
    assert.equal(view(r, null, { now: 1764880213 + 9 }).well.fill, 9 / 600);
    // gsr holds 10 minutes at most.
    assert.equal(view(r, null, { now: 1764880213 + 4000 }).well.left, "buffer 10:00 of 10:00");
    assert.equal(view(r, null, { now: 1764880213 + 4000 }).well.fill, 1);
    assert.equal(view(r, null, { now: 1764880213 }).shortcuts[1].label, "Save the last 0:01");
    assert.equal(view(tweak("off", { settings: { length: 300 } })).well.right, "length 5 min");
});

t("the encoder line: codec, rate, file, audio, in the display names", () => {
    const line = fields => view(tweak("off", { settings: fields })).well.lines[0];
    assert.equal(line({}), "HEVC · CBR 40 Mb/s · mkv · system audio");
    assert.equal(line({ rate: "qp" }), "HEVC · QP very high · mkv · system audio");
    assert.equal(line({ rate: "vbr", quality: "ultra" }), "HEVC · VBR ultra · mkv · system audio");
    assert.equal(line({ microphone: true }), "HEVC · CBR 40 Mb/s · mkv · system audio + mic");
    assert.equal(line({ codec: "h264_software", kbps: 22000, container: "mp4" }), "H.264 (CPU) · CBR 22 Mb/s · mp4 · system audio");
    assert.equal(line({ codec: "av1_10bit", kbps: 60000 }), "AV1 10-bit · CBR 60 Mb/s · mkv · system audio");
    assert.equal(line({ codec: "hevc_10bit" }), "HEVC 10-bit · CBR 40 Mb/s · mkv · system audio");
});

t("monitors gsr does not list go through the portal; FALLBACK is never listed", () => {
    const monitors = MONITORS.concat([{ name: "FALLBACK", width: 1920, height: 1080, refresh: 60, disabled: false }]);
    const v = view(tweak("off", { kmsMonitors: ["DP-2"] }), null, { monitors });
    const mons = v.groups[0].rows.filter(r => r.kind === "monitor");
    assert.deepEqual(mons.map(r => [r.name, r.chip, r.line, r.warn]), [
        ["DP-1", { label: "portal", colour: "orange" }, "2560×1440 @ 144 Hz", "Through the portal: DP-1 has no direct scanout while it records."],
        ["DP-2", { label: "KMS", colour: "green" }, "2560×1440 @ 60 Hz · keeps direct scanout", ""]
    ]);
    assert.deepEqual(rowById(v, "monitor:DP-1").keys, [{ key: "Enter", label: "record this" }]);
    // Its warning shows only while it is selected, as a window's does.
    assert.equal(rowById(view(tweak("off", { kmsMonitors: ["DP-2"] }), { selected: "monitor:DP-2" }, { monitors }), "monitor:DP-1").warn, "");
    // gsr found no monitor: all through the portal.
    assert.ok(view(tweak("off", { kmsMonitors: [] })).groups[0].rows.every(r => r.chip.label === "portal"));
    // Nothing known (desk-replay down, or no kmsMonitors in its file): KMS.
    assert.equal(view(null, null, { monitors }).groups[0].rows.filter(r => r.chip.label === "KMS").length, 2);
    assert.equal(view(null, null, { monitors }).groups[0].rows.some(r => r.name === "FALLBACK"), false);
    assert.equal(view(tweak("off", { kmsMonitors: null })).groups[0].rows[0].chip.label, "KMS");
    // The well says how the running gsr captures, from `capture` alone: a
    // list that changed under it (gsr found no monitor since) changes the
    // rows' chips, not what is running.
    const on = tweak("manual-monitor", { target: { kind: "monitor", name: "DP-1" }, capture: "portal" });
    assert.equal(view(on).well.lines[0], "capture portal · DP-1");
    const since = tweak("manual-monitor", { kmsMonitors: [] });
    assert.equal(view(since).well.lines[0], "capture KMS DP-2");
    assert.equal(rowById(view(since), "monitor:DP-2").chip.label, "recording");
    assert.equal(rowById(view(since), "monitor:DP-1").chip.label, "portal");
});

t("procBytes: gsr's VmRSS and MemAvailable, from /proc", () => {
    const status = "Name:\tgpu-screen-reco\nPid:\t7340\nVmPeak:\t 4200000 kB\nVmRSS:\t 2246094 kB\nThreads:\t12\n";
    assert.equal(R.procBytes(status, "VmRSS"), 2246094 * 1024);
    assert.equal(R.procBytes("MemTotal:       32000000 kB\nMemFree:         1000000 kB\nMemAvailable:   16015625 kB\n", "MemAvailable"), 16015625 * 1024);
    assert.equal(R.procBytes("", "VmRSS"), null);
    assert.equal(R.procBytes("Name:\tx\n", "VmRSS"), null);
});

t("E turns to the Settings page on LENGTH; E again turns back", () => {
    const v = view(replay("armed"));
    const d = R.decide(v, R.initialUi(), "E", false);
    assert.equal(d.kind, "ui");
    assert.deepEqual([d.ui.page, d.ui.setting], ["settings", "length"]);
    const s = view(replay("armed"), d.ui);
    assert.equal(s.page, "settings");
    assert.equal(s.title, "Settings");
    assert.deepEqual(s.header, v.header);
    assert.equal(R.decide(s, d.ui, "E", false).ui.page, "main");
    assert.equal(R.decide(s, d.ui, "E", true).kind, "none");
    assert.equal(R.decide(s, d.ui, "Esc", false).kind, "close");
    assert.equal(R.decide(s, d.ui, "Enter", false).kind, "none");
    assert.deepEqual(R.decide(s, d.ui, "O", false), Object.assign({}, OPEN, { ui: d.ui }));
    assert.equal(view(replay("armed"), { page: "main" }).title, "Recording");
});

t("Settings while recording: LENGTH alone can change, with the clip sizes and RAM", () => {
    const v = page(replay("armed"));
    // The portal strip stays on the main page.
    assert.deepEqual(strips(v), []);
    assert.deepEqual(v.settings.groups.map(g => [g.title, g.note, g.rows.map(r => r.label)]), [
        ["SAVES", "applies at once", ["LENGTH"]],
        ["ENCODER", "off while recording · B stops it", ["CODEC", "RATE", "BITRATE", "FILE", "AUDIO"]]
    ]);
    assert.deepEqual(rowsOf(v).map(r => [r.key, r.dim, r.selected, r.warn]), [
        ["length", false, true, ""], ["codec", true, false, ""], ["rate", true, false, ""],
        ["kbps", true, false, ""], ["container", true, false, ""], ["microphone", true, false, ""]
    ]);
    assert.deepEqual(rowsOf(v).map(chips), [
        ["1 min (0.3 GB)", "*2 min (0.6 GB)", "5 min (1.5 GB)", "10 min (3.0 GB)"],
        ["H.264", "*HEVC", "HEVC 10-bit"],
        ["*CBR", "QP", "VBR"],
        ["22 Mb/s (1.8 GB RAM)", "32 Mb/s (2.5 GB RAM)", "*40 Mb/s (3.1 GB RAM)", "60 Mb/s (4.6 GB RAM)"],
        ["*mkv", "mp4"],
        ["*system", "system + mic"]
    ]);
    assert.deepEqual(v.settings.keys, ["length"]);
    assert.equal(ram(v), "in RAM [2.3 GB], 3.1 GB once 10 min in · 16 GB available");
    // Before the first read of gsr's memory.
    assert.equal(ram(page(replay("armed"), null, { memory: { rss: null, available: null } })), "while on, gsr holds up to the last 10 min: [3.1 GB]");
    assert.equal(hints(v), "← → length | B buffer off | S save | E back | Esc close");
    // A selection on an encoder row falls back to LENGTH.
    assert.equal(page(replay("armed"), { setting: "codec" }).setting, "length");
    assert.equal(R.decide(v, SETTINGS, "Down", false).ui.setting, "length");
    assert.equal(R.decide(v, SETTINGS, "End", false).ui.setting, "length");
    assert.deepEqual(R.decide(v, SETTINGS, "S", false).command, ["desk-replay", "save"]);
    assert.deepEqual(R.decide(v, SETTINGS, "B", false).command, ["desk-replay", "stop"]);
});

t("Settings: ← → change LENGTH by one, as `desk-replay set`, and stop at the ends", () => {
    const v = page(replay("armed"));
    assert.deepEqual(set(v, "Right"), { kind: "run", ui: SETTINGS, command: ["desk-replay", "set", "length=300"], echo: true });
    assert.deepEqual(set(v, "L").command, ["desk-replay", "set", "length=300"]);
    assert.deepEqual(set(v, "Left").command, ["desk-replay", "set", "length=60"]);
    assert.deepEqual(set(v, "H").command, ["desk-replay", "set", "length=60"]);
    assert.equal(R.decide(v, SETTINGS, "Right", true).kind, "none");
    assert.equal(set(page(tweak("armed", { settings: { length: 600 } })), "Right").kind, "none");
    assert.equal(set(page(tweak("armed", { settings: { length: 60 } })), "Left").kind, "none");
    // Only a `set` has its line of output shown on success.
    assert.equal(R.decide(v, SETTINGS, "S", false).echo, undefined);
    // On the main page ← → do nothing.
    assert.equal(R.decide(view(replay("armed")), R.initialUi(), "Right", false).kind, "none");
});

t("Settings while saving: the saving strip, no S", () => {
    const v = page(tweak("saving", { lastError: { text: "gsr-cli failed", at: 1764880270 } }));
    assert.deepEqual(strips(v), [["red", "20:31 gsr-cli failed"], ["cyan", "Saving the replay…"]]);
    assert.equal(v.settings.groups[1].note, "off while recording · B stops it");
    assert.deepEqual(v.settings.keys, ["length"]);
    assert.equal(ram(v), "in RAM [2.3 GB], 3.1 GB once 10 min in · 16 GB available");
    assert.equal(hints(v), "← → length | B buffer off | E back | Esc close");
    assert.equal(set(v, "S").text, "Already saving.");
});

t("Settings while off: every row changes, at once, for the next start", () => {
    const v = page(replay("off"));
    assert.deepEqual(strips(v), []);
    assert.deepEqual(v.settings.groups.map(g => g.note), ["applies at once", "applies at once while off"]);
    assert.deepEqual(v.settings.keys, ["length", "codec", "rate", "kbps", "container", "microphone"]);
    assert.ok(rowsOf(v).every(r => !r.dim));
    assert.equal(ram(v), "while on, gsr holds up to the last 10 min: [3.1 GB] · 16 GB available");
    assert.equal(hints(v), "↑↓ select | ← → change | B buffer on | E back | Esc close");
    assert.equal(R.decide(v, SETTINGS, "Down", false).ui.setting, "codec");
    assert.equal(R.decide(v, SETTINGS, "J", true).ui.setting, "codec");
    assert.equal(R.decide(v, SETTINGS, "End", false).ui.setting, "microphone");
    const atMic = page(replay("off"), { setting: "microphone" });
    assert.equal(R.decide(atMic, atMic, "K", false).ui.setting, "container");
    assert.equal(R.decide(atMic, atMic, "Home", false).ui.setting, "length");
    const cmd = (key, side) => set(page(replay("off"), { setting: key }), side, { setting: key }).command;
    assert.deepEqual(cmd("codec", "Right"), ["desk-replay", "set", "codec=hevc_10bit"]);
    assert.deepEqual(cmd("codec", "Left"), ["desk-replay", "set", "codec=h264"]);
    assert.deepEqual(cmd("rate", "Right"), ["desk-replay", "set", "rate=qp"]);
    assert.equal(cmd("rate", "Left"), undefined);
    assert.deepEqual(cmd("kbps", "Right"), ["desk-replay", "set", "kbps=60000"]);
    assert.deepEqual(cmd("container", "Right"), ["desk-replay", "set", "container=mp4"]);
    assert.equal(cmd("container", "Left"), undefined);
    assert.deepEqual(cmd("microphone", "Right"), ["desk-replay", "set", "microphone=true"]);
    assert.equal(cmd("microphone", "Left"), undefined);
    assert.deepEqual(set(page(tweak("off", { settings: { microphone: true } }), { setting: "microphone" }), "Left").command, ["desk-replay", "set", "microphone=false"]);
    // B goes to the picker, on the main page; during gamemode it starts.
    const b = set(v, "B");
    assert.deepEqual([b.kind, b.ui.page, b.ui.picking, b.ui.selected], ["ui", "main", true, "monitor:DP-1"]);
    assert.deepEqual(set(page(tweak("off", { gamemode: true })), "B").command, ["desk-replay", "start", "game"]);
    assert.equal(set(v, "S").text, "Nothing to save: the replay buffer is off.");
    // A failed start keeps its red strip here.
    assert.deepEqual(strips(page(replay("failed"))), [["red", "20:31 Could not start recording DP-1: monitor not found."]]);
});

t("Settings while waiting: as off, B stops", () => {
    const v = page(replay("waiting"));
    assert.equal(v.settings.groups[1].note, "applies at once while waiting");
    assert.equal(v.settings.keys.length, 6);
    assert.equal(hints(v), "↑↓ select | ← → change | B buffer off | E back | Esc close");
    assert.equal(ram(v), "while on, gsr holds up to the last 10 min: [3.1 GB] · 16 GB available");
});

t("Settings with QP or VBR: QUALITY for BITRATE, no clip sizes, no RAM figures", () => {
    const v = page(tweak("off", { settings: { rate: "qp" } }), { setting: "rate" });
    assert.deepEqual(rowsOf(v).map(r => r.label), ["LENGTH", "CODEC", "RATE", "QUALITY", "FILE", "AUDIO"]);
    assert.deepEqual(chips(settingRow(v, "length")), ["1 min", "*2 min", "5 min", "10 min"]);
    assert.deepEqual(chips(settingRow(v, "quality")), ["medium", "high", "*very high", "ultra"]);
    assert.deepEqual(v.settings.keys, ["length", "codec", "rate", "quality", "container", "microphone"]);
    assert.equal(ram(v), "with QP the size follows the picture, so neither clip size nor RAM can be told in advance");
    assert.deepEqual(set(v, "Left", { setting: "rate" }).command, ["desk-replay", "set", "rate=cbr"]);
    assert.deepEqual(set(page(tweak("off", { settings: { rate: "qp" } }), { setting: "quality" }), "Right", { setting: "quality" }).command, ["desk-replay", "set", "quality=ultra"]);
    const vbr = page(tweak("armed", { settings: { rate: "vbr", quality: "high" } }));
    assert.equal(ram(vbr), "with VBR the size follows the picture, so neither clip size nor RAM can be told in advance");
    assert.deepEqual(chips(settingRow(vbr, "length")), ["1 min", "*2 min", "5 min", "10 min"]);
});

t("Settings on a host with only the CPU encoder, and when the encoders could not be listed", () => {
    const cpu = page(tweak("off", { settings: { codec: "h264_software" }, choices: { codec: ["h264_software"], rate: ["cbr", "qp"] } }), { setting: "codec" });
    assert.deepEqual(chips(settingRow(cpu, "codec")), ["*H.264 (CPU)"]);
    assert.equal(settingRow(cpu, "codec").warn, "No hardware encoder: gsr encodes on the CPU.");
    assert.deepEqual(chips(settingRow(cpu, "rate")), ["*CBR", "QP"]);
    assert.equal(settingRow(cpu, "rate").warn, "The CPU encoder has no VBR.");
    assert.equal(set(cpu, "Right", { setting: "codec" }).kind, "none");
    assert.equal(set(cpu, "Left", { setting: "codec" }).kind, "none");
    const unlisted = page(tweak("off", { encodersListed: false, choices: { codec: ["hevc"] } }));
    assert.deepEqual(chips(settingRow(unlisted, "codec")), ["*HEVC"]);
    assert.equal(settingRow(unlisted, "codec").warn, "Could not list the encoders (gpu-screen-recorder --info failed): keeping HEVC.");
    assert.equal(settingRow(unlisted, "rate").warn, "");
    assert.equal(settingRow(page(replay("off")), "codec").warn, "");
});

t("desk-replay down: its last settings, dimmed; nothing can change", () => {
    const last = replay("armed");
    const v = view(null, null, { last });
    assert.deepEqual(v.well, { left: "buffer —", right: "length 2 min", fill: -1, lines: ["HEVC · CBR 40 Mb/s · mkv · system audio"] });
    assert.equal(v.shortcuts[1].label, "Save the replay");
    assert.equal(hints(v), "↑↓ select | E settings | O clips in Files | Esc close");
    // The monitors are as KMS: nothing is known of gsr now.
    assert.equal(v.groups[0].rows[0].chip.label, "KMS");
    const d = R.decide(v, R.initialUi(), "E", false);
    assert.deepEqual([d.ui.page, d.ui.setting], ["settings", ""]);
    const s = page(null, d.ui, { last });
    assert.equal(s.page, "settings");
    assert.deepEqual(s.header, { word: "off", colour: "dim", meta: "recorder not running" });
    assert.deepEqual(strips(s), []);
    assert.deepEqual(s.settings.groups.map(g => g.note), ["", ""]);
    assert.ok(rowsOf(s).every(r => r.dim && !r.selected));
    assert.equal(chips(settingRow(s, "kbps"))[2], "*40 Mb/s (3.1 GB RAM)");
    assert.deepEqual(s.settings.keys, []);
    assert.equal(s.setting, "");
    assert.deepEqual(s.settings.ram, []);
    assert.equal(hints(s), "E back | Esc close");
    for (const k of ["Up", "Down", "Home", "Left", "Right", "Enter"])
        assert.equal(R.decide(s, d.ui, k, false).kind, "none");
    for (const k of ["B", "S"])
        assert.equal(R.decide(s, d.ui, k, false).text, "The recorder is not running (desk-replay.service).");
    assert.equal(R.decide(s, d.ui, "E", false).ui.page, "main");
    // The page asked for while nothing is known shows the main page.
    assert.equal(view(null, SETTINGS).page, "main");
});

t("the chords are the binds in bindings.lua", () => {
    const keys = chord => chord.map(k => k.toUpperCase()).join(" + ");
    assert.match(BINDINGS, new RegExp(`"${keys(R.CHORDS.toggle).replace(/\+/g, "\\+")}"[^\\n]*desk-replay toggle`));
    assert.match(BINDINGS, new RegExp(`"${keys(R.CHORDS.save).replace(/\+/g, "\\+")}"[^\\n]*desk-replay save`));
});

console.log(`ok: ${n} recording-panel tests`);
