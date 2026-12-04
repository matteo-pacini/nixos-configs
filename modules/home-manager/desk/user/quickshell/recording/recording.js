// The recording panel's and bar item's decisions, from the replay
// recorder's state file. Plain JavaScript so node can run it too. Times in
// the state files are unix seconds; `now` is passed in, in seconds.
//
// Contract:
//
// read(text) -> replay | null
//   text: $XDG_RUNTIME_DIR/desk/replay.json as read ("" when missing).
//   null when there is no readable state: desk-replay is not running.
// readGamemode(text) -> { active, since }
//   $XDG_RUNTIME_DIR/desk/gamemode.json; missing or unreadable is inactive.
// state(replay) -> "down" | "off" | "waiting" | "on" | "saving"
// seq(replay) -> number | null, lastSave.seq
// blinks(before, after) -> bool
//   before, after: seq() of the previous and the new reading; before is
//   undefined until the first reading, which never blinks.
// bar(replay, open) -> { look, colour }
//   look: state(), or "attention" while off with an error; colour "dim",
//   "orange", "yellow", "green", "cyan", or "purple" while the panel is open
//   (saving keeps its cyan).
// view(input, ui) -> {
//   header: { word, colour, meta },
//   strips: [{ tone, parts: [{ text, code }] }],   in drawn order
//   well: null | { left, right, fill (0..1, or -1 for no meter), lines: [text] },
//   shortcuts: [{ label, keys: [cap], dim }],
//   groups: [{ title, note, rows: [row] }],         empty groups left out
//   nix: [{ label, file }],
//   ids: [id] in drawn order, selected: id | "",
//   hints: [[key, label]],                         for KeyHints
//   bar: as bar(replay, false)
// }
//   input: { replay, gamemode, monitors, windows, locked, now }
//     monitors: [{ name, width, height, refresh, disabled }]
//     windows: [windowOf(…)], in Hyprland's order
//     locked: [{ label, file }] from recording/locked.json, or null
//   row: { id, kind: "monitor"|"window"|"clip", glyph, name, chip: null |
//     { label, colour }, current, line, warn, keys: [{ key, label }],
//     selected }
// windowOf(ipc, known) -> { address, class, title, monitor, fullscreen,
//   mapped, hidden, width, height, pid, focus }
//   ipc: the window's object from `hyprctl clients -j` (Quickshell's
//   lastIpcObject), or undefined while Hyprland has not been asked; known:
//   { address ("0x…" or ""), title, monitor (name or ""), appId }. A window
//   with no ipc counts as unmapped.
// initialUi() -> { selected: "", picking: false }
// picking(ui, v) -> ui: the picker's first row selected, `picking` on
// decide(v, ui, key, repeat) -> { kind, ui, command, text }
//   key: "Up" "Down" "Home" "End" "J" "K" "Enter" "B" "S" "Esc".
//   kind "none" | "ui" | "run" (command: argv; its failure is said) |
//   "open" (command: argv, detached) | "say" (text) | "close".

// Hyprland's own chords for the two recorder binds (user/hypr/bindings.lua),
// as the cheat sheet draws them; the panel check holds them to that file.
const CHORDS = {
    toggle: ["Super", "Ctrl", "R"],
    save: ["Super", "Alt", "S"]
};

const GLYPH = {
    monitor: "\u{f0379}",
    window: "\u{f0614}",
    clip: "\u{f0230}"
};

const STOP_WORDS = {
    "manual": "turned off by hand",
    "gamemode-ended": "stopped with the game",
    "window-closed": "window closed",
    "failed": "failed"
};

function read(text) {
    if (typeof text !== "string" || text.trim() === "")
        return null;
    let r;
    try {
        r = JSON.parse(text);
    } catch (e) {
        return null;
    }
    if (r === null || typeof r !== "object" || !["off", "waiting", "on", "saving"].includes(r.state))
        return null;
    return {
        state: r.state,
        why: r.why === "gamemode" || r.why === "manual" ? r.why : null,
        offUntilNextGame: r.offUntilNextGame === true,
        gamemode: r.gamemode === true,
        target: target(r.target),
        lastTarget: target(r.lastTarget),
        since: typeof r.since === "number" ? r.since : null,
        replaySeconds: typeof r.replaySeconds === "number" ? r.replaySeconds : null,
        directory: typeof r.directory === "string" ? r.directory : "",
        lastSave: r.lastSave && typeof r.lastSave.seq === "number" ? { seq: r.lastSave.seq, path: String(r.lastSave.path ?? ""), at: Number(r.lastSave.at) || 0 } : null,
        lastStop: r.lastStop && typeof r.lastStop.reason === "string" ? { reason: r.lastStop.reason, at: Number(r.lastStop.at) || 0, detail: String(r.lastStop.detail ?? "") } : null,
        lastError: r.lastError && typeof r.lastError.text === "string" ? { text: r.lastError.text, at: Number(r.lastError.at) || 0 } : null,
        clips: Array.isArray(r.clips) ? r.clips.filter(c => c && typeof c.path === "string").map(c => ({
                path: c.path,
                name: typeof c.name === "string" && c.name ? c.name : c.path.slice(c.path.lastIndexOf("/") + 1),
                bytes: Number(c.bytes) || 0,
                mtime: Number(c.mtime) || 0
            })) : []
    };
}

function target(t) {
    if (!t || typeof t !== "object")
        return null;
    if (t.kind === "window")
        return {
            kind: "window",
            address: String(t.address ?? ""),
            class: String(t.class ?? ""),
            title: String(t.title ?? ""),
            monitor: String(t.monitor ?? ""),
            fullscreen: t.fullscreen === true
        };
    if (t.kind === "monitor" && typeof t.name === "string")
        return { kind: "monitor", name: t.name };
    return null;
}

function readGamemode(text) {
    try {
        const g = JSON.parse(text);
        if (g && g.active === true)
            return { active: true, since: typeof g.since === "number" ? g.since : null };
    } catch (e) {}
    return { active: false, since: null };
}

function state(replay) {
    return replay === null ? "down" : replay.state;
}

function seq(replay) {
    return replay && replay.lastSave ? replay.lastSave.seq : null;
}

function blinks(before, after) {
    return before !== undefined && after !== null && after !== before;
}

function bar(replay, open) {
    const s = state(replay);
    const look = s === "off" && replay.lastError ? "attention" : s;
    if (look === "saving")
        return { look, colour: "cyan" };
    if (open)
        return { look, colour: "purple" };
    const colour = { down: "dim", off: "dim", attention: "orange", waiting: "yellow", on: "green" }[look];
    return { look, colour };
}

function targetText(t) {
    if (!t)
        return "";
    return t.kind === "window" ? "window: " + (t.class || t.address) : "monitor: " + t.name;
}

function clock(at) {
    const d = new Date(at * 1000);
    return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
}

function ago(seconds) {
    if (seconds < 60)
        return "just now";
    if (seconds < 3600)
        return Math.floor(seconds / 60) + " min ago";
    if (seconds < 86400)
        return Math.floor(seconds / 3600) + " h ago";
    return Math.floor(seconds / 86400) + " d ago";
}

function size(bytes) {
    if (bytes >= 1e9)
        return (bytes / 1e9).toFixed(1) + " GB";
    return Math.max(1, Math.round(bytes / 1e6)) + " MB";
}

function header(replay) {
    const s = state(replay);
    if (s === "down")
        return { word: "off", colour: "dim", meta: "recorder not running" };
    const why = replay.why === "gamemode" ? "started with gamemode" : replay.why === "manual" ? "started by hand" : "";
    if (s === "waiting")
        return { word: "waiting", colour: "yellow", meta: [why, "for the game's window"].filter(Boolean).join(" · ") };
    if (s === "on" || s === "saving")
        return { word: s === "on" ? "on" : "saving", colour: s === "on" ? "green" : "cyan", meta: [why, targetText(replay.target)].filter(Boolean).join(" · ") };
    const meta = [];
    if (!replay.offUntilNextGame && replay.lastStop)
        meta.push(STOP_WORDS[replay.lastStop.reason] ?? replay.lastStop.reason);
    if (replay.lastTarget)
        meta.push("last " + targetText(replay.lastTarget));
    if (replay.offUntilNextGame)
        return { word: "off until next game", colour: "orange", meta: meta.join(" · ") };
    return { word: "off", colour: replay.lastError ? "orange" : "dim", meta: meta.join(" · ") };
}

function plain(text) {
    return [{ text, code: false }];
}

function strips(replay, gamemode, ui) {
    const s = state(replay);
    const out = [];
    if (s === "down") {
        out.push({ tone: "orange", parts: [{ text: "The recorder is not running (", code: false }, { text: "desk-replay.service", code: true }, { text: "): nothing here can start or save until it is.", code: false }] });
        return out;
    }
    if (replay.lastError)
        out.push({ tone: "red", parts: plain(`${clock(replay.lastError.at)} ${replay.lastError.text}`) });
    if (s === "saving")
        out.push({ tone: "cyan", parts: plain("Saving the replay…") });
    else if (s === "waiting")
        out.push({ tone: "yellow", parts: plain("gamemode is on: recording starts when the game's window appears.") });
    else if (s === "on" && replay.lastSave && replay.since !== null && replay.lastSave.at >= replay.since)
        out.push({ tone: "green", parts: [{ text: "saved ", code: false }, { text: replay.lastSave.path.slice(replay.lastSave.path.lastIndexOf("/") + 1), code: true }] });
    else if (s === "off") {
        if (replay.lastStop && (replay.lastStop.reason === "window-closed" || replay.lastStop.reason === "failed") && replay.lastStop.detail)
            out.push({ tone: "dim", parts: plain(`Stopped at ${clock(replay.lastStop.at)}: ${replay.lastStop.detail}`) });
        if (ui.picking)
            out.push({ tone: "purple", parts: plain("Choose what to record: Enter starts the replay buffer on it.") });
        else if (replay.offUntilNextGame)
            out.push({ tone: "orange", parts: plain("Turned off during this game. The next game turns it on by itself; B turns it on now, on the game's window.") });
        else if (gamemode)
            out.push({ tone: "dim", parts: plain("Off. B starts it on the game's window.") });
        else
            out.push({ tone: "dim", parts: plain("Off. The next game in gamemode turns it on by itself, on its window; B or Enter on a target below starts it now.") });
    }
    const t = replay.target;
    if ((s === "on" || s === "saving" || s === "waiting") && t && t.kind === "window")
        out.push({ tone: "orange", parts: plain(`Window capture through the portal: ${t.monitor || "its monitor"} has no direct scanout while this runs. If the window closes, the buffer stops.`) });
    return out;
}

function well(replay, now) {
    const s = state(replay);
    if (s !== "on" && s !== "saving" && s !== "waiting")
        return null;
    const len = replay.replaySeconds;
    const t = replay.target;
    const how = !t ? "" : t.kind === "window" ? ["portal", t.monitor, t.fullscreen ? "fullscreen" : ""].filter(Boolean).join(" · ") : "KMS " + t.name;
    if (s === "waiting" || replay.since === null)
        return { left: "buffer —", right: len !== null ? `length ${len} s` : "", fill: -1, lines: how ? ["capture " + how] : [] };
    const held = Math.max(0, now - replay.since);
    const shown = len !== null ? Math.min(held, len) : held;
    return {
        left: len !== null ? `buffer ${Math.floor(shown)} of ${len} s` : `buffer ${Math.floor(shown)} s`,
        right: "",
        fill: len ? Math.min(1, held / len) : -1,
        lines: how ? ["capture " + how] : []
    };
}

function shortcuts(replay, now) {
    const s = state(replay);
    const running = s === "on" || s === "saving" || s === "waiting";
    let saveLen = replay && replay.replaySeconds !== null ? replay.replaySeconds : null;
    if (replay && (s === "on" || s === "saving") && replay.since !== null && saveLen !== null)
        saveLen = Math.max(1, Math.min(saveLen, Math.floor(now - replay.since)));
    return [
        { label: running ? "Turn the replay buffer off" : "Turn the replay buffer on", keys: CHORDS.toggle, dim: s === "down" },
        { label: saveLen !== null ? `Save the last ${saveLen} s` : "Save the replay", keys: CHORDS.save, dim: s !== "on" }
    ];
}

function hz(refresh) {
    return Math.round(Number(refresh) || 0);
}

function sameTarget(t, row) {
    if (!t)
        return false;
    return row.kind === "monitor" ? t.kind === "monitor" && t.name === row.name : t.kind === "window" && t.address === row.address;
}

// Titles of windows Steam, SteamVR and Wine/Proton leave around that are no
// capture target.
const HELPER_TITLES = new Set(["Default IME", "Input", "OpenGL 4.5", "VRStream", "SteamVR Status", "rundll32", "Untitled"]);
// The games window rule's classes (user/hypr/rules.lua).
const GAME_CLASS = /^(steam_app_\d+|.+\.exe)$/;
// Quickshell's app id: the desk's own windows.
const DESK_CLASS = "org.quickshell";

function windowOf(ipc, known) {
    const o = ipc || {};
    const size = o.size && o.size.length >= 2 ? o.size : [0, 0];
    return {
        address: known.address,
        class: o.class || known.appId || "",
        title: known.title || o.title || "",
        monitor: known.monitor,
        fullscreen: (o.fullscreen ?? 0) > 0,
        mapped: ipc !== undefined && ipc !== null && o.mapped !== false,
        hidden: o.hidden === true,
        width: size[0] || 0,
        height: size[1] || 0,
        pid: o.pid ?? -1,
        focus: o.focusHistoryID ?? -1
    };
}

// The windows worth offering: mapped, shown, with a size, on a monitor, named,
// not a helper's or the desk's; of a game's several windows (one pid), the
// focused one, else the largest.
function realWindows(windows) {
    const real = windows.filter(w => w.address && w.mapped && !w.hidden && w.width > 0 && w.height > 0 && w.monitor
        && (w.class || w.title) && w.class !== DESK_CLASS
        && !HELPER_TITLES.has(w.title) && !(w.title === "Steam" && !w.class));
    const best = new Map();
    for (const w of real) {
        if (!GAME_CLASS.test(w.class) || w.pid < 0)
            continue;
        const b = best.get(w.pid);
        const better = b === undefined || (w.focus === 0) || (b.focus !== 0 && w.width * w.height > b.width * b.height);
        if (better)
            best.set(w.pid, w);
    }
    return real.filter(w => !GAME_CLASS.test(w.class) || w.pid < 0 || best.get(w.pid) === w);
}

function pickerRows(input) {
    const replay = input.replay;
    const s = state(replay);
    const running = s === "on" || s === "saving" || s === "waiting";
    const cur = running ? replay.target : null;
    const rows = [];
    for (const m of input.monitors || []) {
        if (m.disabled)
            continue;
        const current = sameTarget(cur, { kind: "monitor", name: m.name });
        rows.push({
            id: "monitor:" + m.name,
            kind: "monitor",
            target: "monitor:" + m.name,
            glyph: GLYPH.monitor,
            name: m.name,
            chip: { label: "KMS", colour: "green" },
            current,
            line: `${m.width}×${m.height} @ ${hz(m.refresh)} Hz · keeps direct scanout`,
            warn: "",
            keys: []
        });
    }
    for (const w of realWindows(input.windows || [])) {
        const current = sameTarget(cur, { kind: "window", address: w.address });
        rows.push({
            id: "window:" + w.address,
            kind: "window",
            target: "window:" + w.address,
            glyph: GLYPH.window,
            name: w.class || w.title,
            chip: { label: "portal", colour: "orange" },
            current,
            line: [w.class ? w.title : "", w.monitor, w.fullscreen ? "fullscreen" : ""].filter(Boolean).join(" · "),
            warn: `Through the portal: ${w.monitor || "its monitor"} has no direct scanout while it records.`,
            keys: []
        });
    }
    return rows;
}

function clipRows(replay, now) {
    if (!replay)
        return [];
    return replay.clips.map(c => ({
        id: "clip:" + c.path,
        kind: "clip",
        path: c.path,
        glyph: GLYPH.clip,
        name: c.name,
        chip: null,
        current: false,
        line: `${size(c.bytes)} · ${ago(Math.max(0, now - c.mtime))}`,
        warn: "",
        keys: []
    }));
}

function enterLabel(row, s) {
    if (row.kind === "clip")
        return "open";
    if (row.current || s === "down")
        return "";
    if (s === "off")
        return "record this";
    return s === "waiting" ? "record this instead" : "record this instead (drops the buffer)";
}

function initialUi() {
    return { selected: "", picking: false };
}

function keep(ids, selected) {
    return ids.includes(selected) ? selected : ids.length ? ids[0] : "";
}

function view(input, ui) {
    const replay = input.replay;
    const now = input.now;
    const s = state(replay);
    const gamemode = replay ? replay.gamemode : input.gamemode && input.gamemode.active === true;
    const picker = pickerRows(input);
    const clips = clipRows(replay, now);
    const ids = picker.concat(clips).map(r => r.id);
    const selected = keep(ids, ui.selected);
    const mark = rows => rows.map(r => {
        const sel = r.id === selected;
        const label = enterLabel(r, s);
        return Object.assign({}, r, {
            selected: sel,
            chip: r.current ? { label: "recording", colour: "purple" } : r.chip,
            warn: sel ? r.warn : "",
            keys: sel && label ? [{ key: "Enter", label }] : []
        });
    });
    const groups = [];
    if (picker.length) {
        const note = s === "down" ? "" : (s === "off" ? "Enter starts" : replay.why === "gamemode" ? "chosen by gamemode" : "B stops");
        groups.push({ title: "CAPTURE", note, rows: mark(picker) });
    }
    if (clips.length)
        groups.push({ title: "CLIPS", note: `${clips.length} newest`, rows: mark(clips) });
    let nix = input.locked;
    if (!nix && replay) {
        nix = [];
        if (replay.replaySeconds !== null)
            nix.push({ label: `Replay length ${replay.replaySeconds} s`, file: "" });
        if (replay.directory)
            nix.push({ label: `Clips in ${replay.directory}`, file: "" });
    }
    const sel = picker.concat(clips).find(r => r.id === selected);
    const hints = [["↑↓", "select"]];
    // The row says what a restart costs; the footer only names the key.
    if (sel && enterLabel(sel, s))
        hints.push(["Enter", enterLabel(sel, s).replace(" (drops the buffer)", "")]);
    if (s !== "down")
        hints.push(["B", s === "off" ? "buffer on" : "buffer off"]);
    if (s === "on")
        hints.push(["S", "save"]);
    hints.push(["Esc", "close"]);
    return {
        state: s,
        gamemode,
        header: header(replay),
        strips: strips(replay, gamemode, ui),
        well: replay ? well(replay, now) : null,
        shortcuts: shortcuts(replay, now),
        groups,
        nix: nix || [],
        ids,
        selected,
        rows: picker.concat(clips),
        hints,
        bar: bar(replay, false)
    };
}

function picking(ui, v) {
    const first = v.rows.find(r => r.kind !== "clip");
    return Object.assign({}, ui, { picking: true, selected: first ? first.id : ui.selected });
}

function move(v, ui, to) {
    if (!v.ids.length)
        return { kind: "none", ui };
    const at = v.ids.indexOf(v.selected);
    const next = to === "Home" ? 0 : to === "End" ? v.ids.length - 1 : Math.max(0, Math.min(v.ids.length - 1, at + (to === "Up" ? -1 : 1)));
    return { kind: "ui", ui: Object.assign({}, ui, { selected: v.ids[next] }) };
}

const DOWN_SAY = "The recorder is not running (desk-replay.service).";

function decide(v, ui, key, repeat) {
    const moves = { Up: "Up", K: "Up", Down: "Down", J: "Down", Home: "Home", End: "End" };
    if (moves[key])
        return move(v, ui, moves[key]);
    if (repeat)
        return { kind: "none", ui };
    const s = v.state;
    const running = s === "on" || s === "saving" || s === "waiting";
    switch (key) {
    case "Esc":
        return { kind: "close", ui };
    case "Enter": {
        const row = v.rows.find(r => r.id === v.selected);
        if (!row)
            return { kind: "none", ui };
        if (row.kind === "clip")
            return { kind: "open", ui, command: ["uwsm", "app", "--", "xdg-open", row.path] };
        if (s === "down")
            return { kind: "say", ui, text: DOWN_SAY };
        if (row.current)
            return { kind: "say", ui, text: `Already recording ${row.name}.` };
        return { kind: "run", ui: Object.assign({}, ui, { picking: false }), command: ["desk-replay", "start", row.target] };
    }
    case "B":
        if (s === "down")
            return { kind: "say", ui, text: DOWN_SAY };
        if (running)
            return { kind: "run", ui, command: ["desk-replay", "stop"] };
        if (v.gamemode)
            return { kind: "run", ui, command: ["desk-replay", "start", "game"] };
        return { kind: "ui", ui: picking(ui, v) };
    case "S":
        if (s === "down")
            return { kind: "say", ui, text: DOWN_SAY };
        if (s === "saving")
            return { kind: "say", ui, text: "Already saving." };
        if (s !== "on")
            return { kind: "say", ui, text: s === "waiting" ? "Nothing to save yet: the game's window has not appeared." : "Nothing to save: the replay buffer is off." };
        return { kind: "run", ui, command: ["desk-replay", "save"] };
    }
    return { kind: "none", ui };
}

if (typeof module !== "undefined")
    module.exports = { CHORDS, GLYPH, read, readGamemode, state, seq, blinks, bar, view, windowOf, initialUi, picking, decide, targetText, size, ago };
