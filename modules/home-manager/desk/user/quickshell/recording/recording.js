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
//   page: "main" | "settings", "settings" only while there are settings
//     to show; title: "Recording" | "Settings"
//   header: { word, colour, meta },                 the same on both pages
//   strips: [{ tone, parts: [{ text, code }] }],   in drawn order
//   main page:
//   well: null | { left, right, fill (0..1, or -1 for no meter), lines: [text] },
//   shortcuts: [{ label, keys: [cap], dim }],
//   groups: [{ title, note, rows: [row] }],         empty groups left out
//   nix: [{ label, file }],
//   ids: [id] in drawn order, selected: id | "",
//   settings page:
//   settings: null | { groups: [{ title, note, rows: [setting] }],
//     ram: [{ text, strong }] (no parts for no line), keys: [key] the rows
//     that can be selected, in drawn order }; null while no settings are
//     known, and then E does not open the page
//   setting: key | "", the selected setting row
//   both:
//   hints: [[key, label]],                         for KeyHints
//   directory: input.directory, which O opens
//   bar: as bar(replay, false)
// }
//   input: { replay, last, gamemode, monitors, windows, locked, directory,
//     memory, now }
//     last: the newest read() that was not null in this shell, or null:
//       while desk-replay is down, its settings are the ones shown
//     monitors: [{ name, width, height, refresh, disabled }]
//     windows: [windowOf(…)], in Hyprland's order
//     locked: [{ label, file }] from recording/locked.json, or null
//     directory: the folder saved replays go to, from host.json, or ""
//     memory: { rss, available }, in bytes or null: gsr's VmRSS
//       (/proc/<replay.pid>/status) and MemAvailable (/proc/meminfo), from
//       procBytes()
//   row: { id, kind: "monitor"|"window", glyph, name, chip: null |
//     { label, colour }, current, line, warn, keys: [{ key, label }],
//     selected }
//   setting: { key (a `desk-replay set` key), label, chips: [{ value,
//     label, sub, on }], warn, dim, selected }
// windowOf(ipc, known) -> { address, class, title, monitor, fullscreen,
//   mapped, hidden, width, height, pid, focus }
//   ipc: the window's object from `hyprctl clients -j` (Quickshell's
//   lastIpcObject), or undefined while Hyprland has not been asked; known:
//   { address ("0x…" or ""), title, monitor (name or ""), appId }. A window
//   with no ipc counts as unmapped.
// procBytes(text, field) -> number | null
//   the "<field>: <n> kB" line of a /proc status or meminfo text, in bytes.
// initialUi() -> { selected: "", picking: false, page: "main", setting: "" }
// picking(ui, v) -> ui: the main page, the picker's first row selected,
//   `picking` on
// decide(v, ui, key, repeat) -> { kind, ui, command, echo, text }
//   key: "Up" "Down" "Home" "End" "J" "K" "Left" "Right" "H" "L" "Enter"
//   "B" "S" "E" "O" "Esc".
//   kind "none" | "ui" | "run" (command: argv; its failure is said. With
//   echo, a `set`: run apart from the other commands, so it is not held up
//   by a save, one at a time, and its one line of output is said on
//   success) | "open" (the panel closes, then command: argv, detached) |
//   "say" (text) | "close".

// Hyprland's own chords for the two recorder binds (user/hypr/bindings.lua),
// as the cheat sheet draws them; the panel check holds them to that file.
const CHORDS = {
    toggle: ["Super", "Ctrl", "R"],
    save: ["Super", "Alt", "S"]
};

const GLYPH = {
    monitor: "\u{f0379}",
    window: "\u{f0614}"
};

const STOP_WORDS = {
    "manual": "turned off by hand",
    "gamemode-ended": "stopped with the game",
    "window-closed": "window closed",
    "failed": "failed"
};

// The settings' display names, the same as desk-replay's `set` lines.
const CODEC_NAMES = { h264: "H.264", hevc: "HEVC", hevc_10bit: "HEVC 10-bit", av1: "AV1", av1_10bit: "AV1 10-bit", h264_software: "H.264 (CPU)" };
const RATE_NAMES = { cbr: "CBR", qp: "QP", vbr: "VBR" };
const QUALITY_NAMES = { medium: "medium", high: "high", very_high: "very high", ultra: "ultra" };
const SETTING_LABELS = { length: "LENGTH", codec: "CODEC", rate: "RATE", kbps: "BITRATE", quality: "QUALITY", container: "FILE", microphone: "AUDIO" };
// Hyprland's headless placeholder output, there while no monitor is.
const PLACEHOLDER_MONITOR = "FALLBACK";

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
        settings: settingsOf(r.settings),
        choices: choicesOf(r.choices),
        encodersListed: r.encodersListed !== false,
        kmsMonitors: Array.isArray(r.kmsMonitors) ? r.kmsMonitors.filter(n => typeof n === "string") : null,
        bufferSeconds: typeof r.bufferSeconds === "number" ? r.bufferSeconds : null,
        pid: typeof r.pid === "number" ? r.pid : null,
        capture: r.capture === "kms" || r.capture === "portal" ? r.capture : null,
        lastSave: r.lastSave && typeof r.lastSave.seq === "number" ? { seq: r.lastSave.seq, path: String(r.lastSave.path ?? ""), at: Number(r.lastSave.at) || 0 } : null,
        lastStop: r.lastStop && typeof r.lastStop.reason === "string" ? { reason: r.lastStop.reason, at: Number(r.lastStop.at) || 0, detail: String(r.lastStop.detail ?? "") } : null,
        lastError: r.lastError && typeof r.lastError.text === "string" ? { text: r.lastError.text, at: Number(r.lastError.at) || 0 } : null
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

// All seven settings or null: desk-replay writes them all, valid.
function settingsOf(s) {
    if (!s || typeof s !== "object")
        return null;
    const ok = typeof s.length === "number" && typeof s.codec === "string" && typeof s.rate === "string"
        && typeof s.kbps === "number" && typeof s.quality === "string" && typeof s.container === "string"
        && typeof s.microphone === "boolean";
    return ok ? { length: s.length, codec: s.codec, rate: s.rate, kbps: s.kbps, quality: s.quality, container: s.container, microphone: s.microphone } : null;
}

function choicesOf(c) {
    const o = c && typeof c === "object" ? c : {};
    const list = (v, type) => Array.isArray(v) ? v.filter(x => typeof x === type) : [];
    return {
        length: list(o.length, "number"),
        codec: list(o.codec, "string"),
        rate: list(o.rate, "string"),
        kbps: list(o.kbps, "number"),
        quality: list(o.quality, "string"),
        container: list(o.container, "string")
    };
}

function procBytes(text, field) {
    const m = typeof text === "string" ? text.match(new RegExp(`^${field}:\\s+(\\d+) kB$`, "m")) : null;
    return m ? Number(m[1]) * 1024 : null;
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

// A duration in seconds as m:ss.
function mss(seconds) {
    const s = Math.floor(seconds);
    return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

function minutes(length) {
    return `${length / 60} min`;
}

function mbps(kbps) {
    return `${kbps / 1000} Mb/s`;
}

function gb(bytes) {
    return `${(bytes / 1e9).toFixed(1)} GB`;
}

// Estimates from the bitrate, in bytes: a clip of `length` seconds, and what
// gsr holds in RAM for its 10 minutes.
function clipBytes(kbps, length) {
    return kbps * 1000 / 8 * (length + 2);
}

function ramBytes(kbps) {
    return kbps * 1000 / 8 * 602 + 130e6;
}

function codecName(codec) {
    return CODEC_NAMES[codec] ?? codec;
}

function encoderLine(st) {
    const rate = st.rate === "cbr" ? `CBR ${mbps(st.kbps)}` : `${RATE_NAMES[st.rate] ?? st.rate} ${QUALITY_NAMES[st.quality] ?? st.quality}`;
    return [codecName(st.codec), rate, st.container, st.microphone ? "system audio + mic" : "system audio"].join(" · ");
}

// Whether a start on monitor `name` captures through KMS: desk-replay sends
// the monitors --list-monitors leaves out through the portal. Not for the
// running gsr, which replay.capture tells: the list can change under it.
function kms(replay, name) {
    return !replay || !replay.kmsMonitors || replay.kmsMonitors.includes(name);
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

function strips(replay, gamemode, ui, page) {
    const s = state(replay);
    const out = [];
    // The Settings page has only these two; the others are the main page's.
    if (page === "settings") {
        if (replay && replay.lastError)
            out.push({ tone: "red", parts: plain(`${clock(replay.lastError.at)} ${replay.lastError.text}`) });
        if (s === "saving")
            out.push({ tone: "cyan", parts: plain("Saving the replay…") });
        return out;
    }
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

// st: the settings shown, which while desk-replay is down are the last known.
function well(replay, st, now) {
    const s = state(replay);
    const len = st ? st.length : null;
    const encoder = st ? [encoderLine(st)] : [];
    if (s === "down" || s === "off")
        return st ? { left: "buffer —", right: `length ${minutes(len)}`, fill: -1, lines: encoder } : null;
    const t = replay.target;
    const how = !t ? "" : t.kind === "window" ? ["portal", t.monitor, t.fullscreen ? "fullscreen" : ""].filter(Boolean).join(" · ")
        : replay.capture === "portal" ? "portal · " + t.name : replay.capture === "kms" ? "KMS " + t.name : t.name;
    const lines = (how ? ["capture " + how] : []).concat(encoder);
    if (s === "waiting" || replay.since === null)
        return { left: "buffer —", right: len !== null ? `length ${minutes(len)}` : "", fill: -1, lines };
    const held = Math.min(Math.max(0, now - replay.since), replay.bufferSeconds ?? Infinity);
    const shown = len !== null ? Math.min(held, len) : held;
    return {
        left: len !== null ? `buffer ${mss(shown)} of ${mss(len)}` : `buffer ${mss(shown)}`,
        right: "",
        fill: len ? shown / len : -1,
        lines
    };
}

function shortcuts(replay, now) {
    const s = state(replay);
    const running = s === "on" || s === "saving" || s === "waiting";
    let saveLen = replay && replay.settings ? replay.settings.length : null;
    if (replay && (s === "on" || s === "saving") && replay.since !== null && saveLen !== null)
        saveLen = Math.max(1, Math.min(saveLen, Math.floor(now - replay.since)));
    return [
        { label: running ? "Turn the replay buffer off" : "Turn the replay buffer on", keys: CHORDS.toggle, dim: s === "down" },
        { label: saveLen !== null ? `Save the last ${mss(saveLen)}` : "Save the replay", keys: CHORDS.save, dim: s !== "on" }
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
        if (m.disabled || m.name === PLACEHOLDER_MONITOR)
            continue;
        const current = sameTarget(cur, { kind: "monitor", name: m.name });
        const direct = kms(replay, m.name);
        rows.push({
            id: "monitor:" + m.name,
            kind: "monitor",
            target: "monitor:" + m.name,
            glyph: GLYPH.monitor,
            name: m.name,
            chip: direct ? { label: "KMS", colour: "green" } : { label: "portal", colour: "orange" },
            current,
            line: `${m.width}×${m.height} @ ${hz(m.refresh)} Hz` + (direct ? " · keeps direct scanout" : ""),
            warn: direct ? "" : `Through the portal: ${m.name} has no direct scanout while it records.`,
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

function enterLabel(row, s) {
    if (row.current || s === "down")
        return "";
    if (s === "off")
        return "record this";
    return s === "waiting" ? "record this instead" : "record this instead (drops the buffer)";
}

// The Settings page for the settings and choices of `known` (replay, or the
// last reading while desk-replay is down). LENGTH applies at once in every
// state; desk-replay refuses the encoder's rows while gsr runs.
function settingsPage(replay, known, memory) {
    const s = state(replay);
    const st = known.settings;
    const ch = known.choices;
    const running = s === "on" || s === "saving";
    const cbr = st.rate === "cbr";
    const row = (key, values, label, sub) => ({
        key,
        label: SETTING_LABELS[key],
        chips: values.map(value => ({ value, label: label(value), sub: sub ? sub(value) : "", on: st[key] === value })),
        warn: "",
        dim: s === "down" || (running && key !== "length")
    });
    const codec = row("codec", ch.codec, codecName);
    if (!known.encodersListed)
        codec.warn = `Could not list the encoders (gpu-screen-recorder --info failed): keeping ${codecName(st.codec)}.`;
    else if (ch.codec.length === 1 && ch.codec[0] === "h264_software")
        codec.warn = "No hardware encoder: gsr encodes on the CPU.";
    const rate = row("rate", ch.rate, r => RATE_NAMES[r] ?? r);
    if (st.codec === "h264_software" && !ch.rate.includes("vbr"))
        rate.warn = "The CPU encoder has no VBR.";
    const encoder = [
        codec,
        rate,
        cbr ? row("kbps", ch.kbps, mbps, k => `${gb(ramBytes(k))} RAM`) : row("quality", ch.quality, q => QUALITY_NAMES[q] ?? q),
        row("container", ch.container, c => c),
        row("microphone", [false, true], m => m ? "system + mic" : "system")
    ];
    const encoderNote = { on: "off while recording · B stops it", saving: "off while recording · B stops it", off: "applies at once while off", waiting: "applies at once while waiting", down: "" }[s];
    const groups = [
        { title: "SAVES", note: s === "down" ? "" : "applies at once", rows: [row("length", ch.length, minutes, cbr ? l => gb(clipBytes(st.kbps, l)) : null)] },
        { title: "ENCODER", note: encoderNote, rows: encoder }
    ];
    const keys = s === "down" ? [] : running ? ["length"] : ["length"].concat(encoder.map(r => r.key));
    let ram = [];
    if (s !== "down" && !cbr)
        ram = [{ text: `with ${RATE_NAMES[st.rate] ?? st.rate} the size follows the picture, so neither clip size nor RAM can be told in advance`, strong: false }];
    else if (s !== "down") {
        const full = gb(ramBytes(st.kbps));
        const available = memory && memory.available !== null ? ` · ${Math.round(memory.available / 1e9)} GB available` : "";
        if (running && memory && memory.rss !== null)
            ram = [{ text: "in RAM ", strong: false }, { text: gb(memory.rss), strong: true }, { text: `, ${full} once 10 min in${available}`, strong: false }];
        else
            ram = [{ text: "while on, gsr holds up to the last 10 min: ", strong: false }, { text: full, strong: true }, { text: available, strong: false }];
    }
    return { groups, ram, keys };
}

function initialUi() {
    return { selected: "", picking: false, page: "main", setting: "" };
}

function keep(ids, selected) {
    return ids.includes(selected) ? selected : ids.length ? ids[0] : "";
}

function view(input, ui) {
    const replay = input.replay;
    const now = input.now;
    const s = state(replay);
    const gamemode = replay ? replay.gamemode : input.gamemode && input.gamemode.active === true;
    const known = replay || input.last || null;
    const st = known ? known.settings : null;
    const settings = st ? settingsPage(replay, known, input.memory) : null;
    const page = ui.page === "settings" && settings ? "settings" : "main";
    const setting = settings ? keep(settings.keys, ui.setting) : "";
    if (settings)
        for (const g of settings.groups)
            for (const r of g.rows)
                r.selected = r.key === setting;
    const picker = pickerRows(input);
    const ids = picker.map(r => r.id);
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
    let nix = input.locked;
    if (!nix && replay && input.directory)
        nix = [{ label: `Clips in ${input.directory}`, file: "" }];
    const sel = picker.find(r => r.id === selected);
    const buffer = ["B", s === "off" ? "buffer on" : "buffer off"];
    let hints;
    if (page === "settings" && s === "down")
        hints = [["E", "back"], ["Esc", "close"]];
    else if (page === "settings" && (s === "on" || s === "saving"))
        hints = [["← →", "length"], buffer].concat(s === "on" ? [["S", "save"]] : [], [["E", "back"], ["Esc", "close"]]);
    else if (page === "settings")
        hints = [["↑↓", "select"], ["← →", "change"], buffer, ["E", "back"], ["Esc", "close"]];
    else {
        hints = [["↑↓", "select"]];
        // The row says what a restart costs; the footer only names the key.
        if (sel && enterLabel(sel, s))
            hints.push(["Enter", enterLabel(sel, s).replace(" (drops the buffer)", "")]);
        if (s !== "down")
            hints.push(buffer);
        if (s === "on")
            hints.push(["S", "save"]);
        if (settings)
            hints.push(["E", "settings"]);
        if (input.directory)
            hints.push(["O", "clips in Files"]);
        hints.push(["Esc", "close"]);
    }
    return {
        page,
        title: page === "settings" ? "Settings" : "Recording",
        state: s,
        gamemode,
        header: header(replay),
        strips: strips(replay, gamemode, ui, page),
        well: well(replay, st, now),
        shortcuts: shortcuts(replay, now),
        groups,
        nix: nix || [],
        ids,
        selected,
        rows: picker,
        settings,
        setting,
        directory: input.directory || "",
        hints,
        bar: bar(replay, false)
    };
}

function picking(ui, v) {
    return Object.assign({}, ui, { page: "main", picking: true, selected: v.rows.length ? v.rows[0].id : ui.selected });
}

// The id `to` ("Up", "Down", "Home", "End") selects in `ids` from `at`, or
// null when there is none.
function step(ids, at, to) {
    if (!ids.length)
        return null;
    const i = ids.indexOf(at);
    return ids[to === "Home" ? 0 : to === "End" ? ids.length - 1 : Math.max(0, Math.min(ids.length - 1, i + (to === "Up" ? -1 : 1)))];
}

// The selected setting's next choice to one side, as a `desk-replay set`;
// nothing past either end.
function change(v, ui, by) {
    const row = [].concat(...v.settings.groups.map(g => g.rows)).find(r => r.key === v.setting);
    if (!row)
        return { kind: "none", ui };
    const next = row.chips[row.chips.findIndex(c => c.on) + by];
    if (!next)
        return { kind: "none", ui };
    return { kind: "run", ui, command: ["desk-replay", "set", `${row.key}=${next.value}`], echo: true };
}

const DOWN_SAY = "The recorder is not running (desk-replay.service).";

function decide(v, ui, key, repeat) {
    const onSettings = v.page === "settings";
    const moves = { Up: "Up", K: "Up", Down: "Down", J: "Down", Home: "Home", End: "End" };
    if (moves[key]) {
        const id = onSettings ? step(v.settings.keys, v.setting, moves[key]) : step(v.ids, v.selected, moves[key]);
        if (id === null)
            return { kind: "none", ui };
        return { kind: "ui", ui: Object.assign({}, ui, onSettings ? { setting: id } : { selected: id }) };
    }
    if (repeat)
        return { kind: "none", ui };
    const s = v.state;
    const running = s === "on" || s === "saving" || s === "waiting";
    const sides = { Left: -1, H: -1, Right: 1, L: 1 };
    if (sides[key] !== undefined)
        return onSettings ? change(v, ui, sides[key]) : { kind: "none", ui };
    switch (key) {
    case "Esc":
        return { kind: "close", ui };
    case "E":
        if (onSettings)
            return { kind: "ui", ui: Object.assign({}, ui, { page: "main" }) };
        if (!v.settings)
            return s === "down" ? { kind: "say", ui, text: DOWN_SAY } : { kind: "none", ui };
        return { kind: "ui", ui: Object.assign({}, ui, { page: "settings", setting: v.settings.keys.length ? v.settings.keys[0] : "" }) };
    case "Enter": {
        if (onSettings)
            return { kind: "none", ui };
        const row = v.rows.find(r => r.id === v.selected);
        if (!row)
            return { kind: "none", ui };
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
    case "O":
        if (!v.directory)
            return { kind: "none", ui };
        return { kind: "open", ui, command: ["uwsm", "app", "--", "xdg-open", v.directory] };
    }
    return { kind: "none", ui };
}

if (typeof module !== "undefined")
    module.exports = { CHORDS, GLYPH, read, readGamemode, state, seq, blinks, bar, view, windowOf, procBytes, initialUi, picking, decide, targetText };
