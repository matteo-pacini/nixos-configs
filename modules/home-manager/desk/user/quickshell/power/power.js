// The power panel's decisions: the state held from desk-power's lines (the
// protocol is in desk-power.py in nixos-configs), and every text, colour,
// key and command the panel and the bar item show from it. Plain JavaScript
// so node can run it too. `limits` is host.json's `power`: { low, critical }
// in percent, and `presets`, the PPD profiles the host offers (all of
// PRESETS when absent).

// The presets in the picker's order: PPD profile, label.
const PRESETS = [
    { profile: "power-saver", label: "Efficient" },
    { profile: "balanced", label: "Balanced" },
    { profile: "performance", label: "Performance" }
];

// The state before the helper has said anything. `helper` is "running",
// "missing" (it could not be started) or "stopped" (it exited);
// `snap` is its last snapshot with ok true, `error` the text of its last
// snapshot with ok false; `refused` is { cmd, message } for the last command
// it could not carry out, until the next command or a restart.
function initial() {
    return { helper: "running", snap: null, error: null, refused: null };
}

function copy(st, changes) {
    return Object.assign({}, st, changes);
}

// One parsed line from the helper.
function apply(st, ev) {
    if (ev === null || typeof ev !== "object")
        return st;
    if (ev.event === "error")
        return copy(st, { refused: { cmd: String(ev.cmd ?? ""), message: String(ev.message ?? "") } });
    if (ev.ok === true)
        return copy(st, { helper: "running", snap: ev, error: null });
    if (ev.ok === false)
        return copy(st, { helper: "running", snap: null, error: String(ev.error ?? "unknown error") });
    return st;
}

// Whether a line shows the helper working, so its restart back-off resets.
function healthy(ev) {
    return ev !== null && typeof ev === "object" && ev.ok === true;
}

// The helper's process ended (`why` "stopped") or never started ("missing").
function helperLost(st, why) {
    return copy(st, { helper: why, snap: null, error: null, refused: null });
}

// A command was written to the helper: an earlier refusal no longer applies.
function sent(st) {
    return copy(st, { refused: null });
}

// Whether the machine has just been unplugged: `snap` (a snapshot, or null)
// is on battery and `before`, the one it follows, was not. The first
// snapshot, as after a helper restart, is never one.
function unplugged(before, snap) {
    return before != null && snap != null && before.onBattery === false && snap.onBattery === true;
}

// Whether busctl's answer for logind's LidClosed says closed ("b true");
// anything else, no answer included, is open.
function lidClosed(out) {
    return /^b true/.test(String(out ?? ""));
}

// The percent shown: the battery driver's own `sysfsCapacity` when the helper
// sends one, else UPower's Percentage. UPower 1.91.5 computes Percentage from
// energy on MacBooks, which can sit under the driver's figure, the one the
// charge limit acts on: 79.76 while the battery is held at 80.
function pct(snap) {
    const raw = typeof snap.sysfsCapacity === "number" ? snap.sysfsCapacity : Number(snap.percent) || 0;
    return Math.round(Math.max(0, Math.min(100, raw)));
}

// Seconds left to the charge limit, or 0 for unknown or already there.
// UPower's TimeToFull is the time to 100%: this takes the share of it left
// to the limit, from UPower's unrounded percent, which TimeToFull comes from.
function timeToLimit(snap) {
    const p = Number(snap.percent) || 0;
    const end = Number(snap.endThreshold) || 0;
    if (!(snap.timeToFull > 0) || p >= end || p >= 100)
        return 0;
    return Math.round(snap.timeToFull * (end - p) / (100 - p));
}

// The charge limit is on: the battery supports one and UPower has it enabled.
function limitOn(snap) {
    return snap.thresholdSupported === true && snap.limited === true;
}

function toppingUp(snap) {
    return snap.thresholdSupported === true && snap.limited === false && !snap.onBattery;
}

// "normal", "low" or "critical": UPower's warning level, or the percent at or
// under the host's limits while on battery.
function level(snap, limits) {
    const p = pct(snap);
    const w = snap.warningLevel;
    const on = snap.onBattery === true;
    if (w === "critical" || w === "action" || (on && typeof limits?.critical === "number" && p <= limits.critical))
        return "critical";
    if (w === "low" || (on && typeof limits?.low === "number" && p <= limits.low))
        return "low";
    return "normal";
}

// What the battery is doing: "battery", "low", "critical" (on battery),
// "charging", "held" (stopped at the limit), "topup" (charging past the
// limit), "full", or "ac" (plugged in, none of those).
function kind(snap, limits) {
    if (snap.onBattery) {
        const l = level(snap, limits);
        return l === "normal" ? "battery" : l;
    }
    if (snap.state === "fully-charged")
        return limitOn(snap) && pct(snap) < 100 ? "held" : "full";
    if (toppingUp(snap))
        return "topup";
    if (snap.state === "charging")
        return "charging";
    if (snap.state === "pending-charge")
        return "held";
    return "ac";
}

// Seconds as "4:10" for the bar.
function clock(s) {
    const m = Math.round(s / 60);
    return `${Math.floor(m / 60)}:${String(m % 60).padStart(2, "0")}`;
}

// Seconds as "4 h 10 min", "52 min", "under a minute".
function duration(s) {
    const m = Math.round(s / 60);
    if (m < 1)
        return "under a minute";
    const h = Math.floor(m / 60);
    return h === 0 ? `${m} min` : m % 60 === 0 ? `${h} h` : `${h} h ${m % 60} min`;
}

// Tone names, read by the QML as palette colours.
const FILL = { battery: "fg", low: "orange", critical: "red", charging: "green", held: "dim", topup: "cyan", full: "green", ac: "fg" };
const TEXT = { low: "orange", critical: "red", held: "soft", full: "soft" };

// The bar item. Without a reading: an empty outline and "–%", dimmed.
// Otherwise { fill 0..1, fillTone, bolt, tick (0..1, or -1 for none),
// tickDashed (the limit is lifted), text "64%", textTone, time "4:10" or ""
// (on battery only, and only while UPower has an estimate), timeTone }.
function bar(st, limits) {
    const snap = st.snap;
    if (!snap)
        return { known: false, fill: 0, fillTone: "dim", bolt: false, tick: -1, tickDashed: false, text: "–%", textTone: "dim", time: "", timeTone: "dim" };
    const k = kind(snap, limits);
    const battery = snap.onBattery === true;
    return {
        known: true,
        fill: pct(snap) / 100,
        fillTone: FILL[k],
        bolt: k === "charging" || k === "topup",
        tick: snap.thresholdSupported === true ? Math.max(0, Math.min(100, Number(snap.endThreshold) || 0)) / 100 : -1,
        tickDashed: toppingUp(snap),
        text: `${pct(snap)}%`,
        textTone: TEXT[k] ?? "fg",
        time: battery && snap.timeToEmpty > 0 ? clock(snap.timeToEmpty) : "",
        timeTone: k === "battery" ? "soft" : TEXT[k]
    };
}

// The line under the percent at the top of the panel.
function status(snap, limits) {
    const k = kind(snap, limits);
    const end = snap.endThreshold;
    switch (k) {
    case "battery":
    case "low":
    case "critical": {
        const head = k === "battery" ? "On battery" : `On battery, ${k}`;
        return snap.timeToEmpty > 0 ? `${head} · about ${duration(snap.timeToEmpty)} left` : `${head} · estimating the time left`;
    }
    case "charging": {
        const to = limitOn(snap) ? `Charging to the ${end}% limit` : "Charging";
        const time = limitOn(snap) ? timeToLimit(snap) : snap.timeToFull;
        return time > 0 ? `${to} · about ${duration(time)}` : to;
    }
    case "held":
        return `Plugged in · held at the ${end}% limit`;
    case "topup":
        return "Plugged in · topping up to 100%";
    case "full":
        return "Plugged in · full";
    default:
        return "Plugged in";
    }
}

// The preset picker: null without a power-profiles service. Otherwise
// { segments: [{ profile, label, key, active }], enabled (on battery only),
// ringed (on AC: the active one is the battery choice, not what runs),
// strip: the line shown on AC, or "" }. The segments are the presets both the
// host and the service offer, keyed "1", "2"… in order. An active profile
// not among them marks the nearest segment in PRESETS' order (the earlier on
// a tie) active instead; that segment's key still sets its profile.
function picker(snap, limits) {
    if (snap.profile === null || snap.profile === undefined || !Array.isArray(snap.profiles) || snap.profiles.length === 0)
        return null;
    const wanted = Array.isArray(limits?.presets) ? limits.presets : PRESETS.map(p => p.profile);
    const shown = PRESETS.filter(p => wanted.includes(p.profile) && snap.profiles.includes(p.profile));
    let active = snap.profile;
    if (!shown.some(p => p.profile === active)) {
        const at = PRESETS.findIndex(p => p.profile === active);
        const dist = p => Math.abs(PRESETS.indexOf(p) - at);
        active = at < 0 || shown.length === 0 ? null : shown.reduce((best, p) => dist(p) < dist(best) ? p : best).profile;
    }
    const segments = shown.map((p, i) => Object.assign({ key: String(i + 1), active: p.profile === active }, p));
    const enabled = snap.onBattery === true;
    const chosen = segments.find(s => s.active);
    return {
        segments,
        enabled,
        ringed: !enabled,
        strip: enabled ? "" : `On AC: desktop mode. ${chosen ? chosen.label : "The chosen preset"} applies when you unplug.`
    };
}

// The charge section: null when the battery has no charge limit. Otherwise
// { meter: { fill, fillTone, tick, from (the top-up's part starts here, or -1) },
// limit (the row's text), button: { label, key ("F" or ""), enabled },
// strip: { text, tone } or null }.
function charge(snap, limits) {
    if (snap.thresholdSupported !== true)
        return null;
    const k = kind(snap, limits);
    const p = pct(snap);
    const end = snap.endThreshold;
    const tick = Math.max(0, Math.min(100, Number(end) || 0)) / 100;
    const topup = toppingUp(snap);
    const meter = {
        fill: p / 100,
        fillTone: topup ? "dim" : FILL[k],
        tick,
        from: topup && p > end ? tick : -1
    };
    let button, strip = null;
    if (snap.onBattery) {
        button = { label: "Plug in to charge to 100% once", key: "", enabled: false };
    } else if (topup) {
        const time = snap.timeToFull > 0 ? ` · about ${duration(snap.timeToFull)} to full` : "";
        strip = { text: `Topping up to 100% · ${p}%${time}`, tone: "cyan" };
        button = { label: "Cancel", key: "F", enabled: true };
    } else if (limitOn(snap) && p >= 99) {
        strip = { text: `Charged to 100%. The ${end}% limit is back on; charging resumes below ${snap.startThreshold}%.`, tone: "green" };
        button = { label: "Charge to 100% once", key: "", enabled: false };
    } else {
        if (limitOn(snap) && p > end)
            strip = { text: `At ${p}%, above the ${end}% limit; charging resumes below ${snap.startThreshold}%.`, tone: "soft" };
        button = { label: "Charge to 100% once", key: "F", enabled: true };
    }
    return {
        meter,
        limit: limitOn(snap) || topup ? `${end}% · charging restarts under ${snap.startThreshold}%` : "off",
        button,
        strip
    };
}

// The figures under the meter: [label, value] pairs. Capacity, now against
// design, only when both are known; its percent is their ratio, so it
// always agrees with the two figures shown beside it.
function stats(snap) {
    const rows = [];
    const now = snap.energyFull, design = snap.energyFullDesign;
    if (typeof now === "number" && now > 0 && typeof design === "number" && design > 0)
        rows.push(["capacity", `${now.toFixed(1)} Wh of ${design.toFixed(1)} Wh · ${Math.round(now / design * 100)}%`]);
    if (typeof snap.cycles === "number" && snap.cycles >= 0)
        rows.push(["cycles", String(snap.cycles)]);
    return rows;
}

// The figures under the meter as a two-column grid's cells, label then
// value: the limit when `c` (charge()) is not null, then the `rows` of
// stats().
function figures(c, rows) {
    // Not Array.prototype.flat: Qt's JavaScript engine does not have it.
    const cells = c ? ["limit", c.limit] : [];
    for (const [label, value] of rows)
        cells.push(label, value);
    return cells;
}

// The text about the last refused command, or "".
function refusedText(st) {
    const r = st.refused;
    if (!r)
        return "";
    const what = r.cmd === "topup on" ? "Could not start the top-up" : r.cmd === "topup off" ? "Could not cancel the top-up" : r.cmd.startsWith("profile ") ? "Could not set the preset" : `"${r.cmd}" failed`;
    return r.message !== "" ? `${what}: ${r.message}` : `${what}.`;
}

// The open panel: { single } with a text alone while there is no reading,
// else { single: "", percent, status, fill, fillTone, bolt, picker, charge,
// figures, refused }.
function view(st, limits) {
    if (st.helper === "missing")
        return { single: "The power helper is not installed (desk-power is not on PATH)." };
    if (st.helper === "stopped")
        return { single: "The power helper stopped; starting it again." };
    if (st.error !== null)
        return { single: `No battery reading: ${st.error}` };
    if (!st.snap)
        return { single: "Waiting for the power helper…" };
    const snap = st.snap;
    const b = bar(st, limits);
    const c = charge(snap, limits);
    return {
        single: "",
        percent: b.text,
        status: status(snap, limits),
        fill: b.fill,
        fillTone: b.fillTone,
        bolt: b.bolt,
        tick: b.tick,
        tickDashed: b.tickDashed,
        picker: picker(snap, limits),
        charge: c,
        figures: figures(c, stats(snap)),
        refused: refusedText(st)
    };
}

// What a key does in the open panel: { kind: "none" | "close" | "send", cmd }.
// `name` is "Esc", "1", "2", "3" or "F". A held key acts once.
function key(st, limits, name, repeat) {
    const none = { kind: "none", cmd: "" };
    if (name === "Esc")
        return repeat ? none : { kind: "close", cmd: "" };
    if (repeat || !st.snap || st.helper !== "running")
        return none;
    const snap = st.snap;
    if (name === "F") {
        const c = charge(snap, limits);
        if (!c || !c.button.enabled)
            return none;
        return { kind: "send", cmd: toppingUp(snap) ? "topup off" : "topup on" };
    }
    const p = picker(snap, limits);
    const seg = p && p.enabled ? p.segments.find(s => s.key === name) : undefined;
    // An active segment standing in for a hidden profile still sets its own.
    if (!seg || seg.profile === snap.profile)
        return none;
    return { kind: "send", cmd: `profile ${seg.profile}` };
}

// The footer's [key, action] pairs: only keys that do something now.
function hints(st, limits) {
    const out = [];
    const snap = st.snap;
    if (snap && st.helper === "running") {
        const p = picker(snap, limits);
        if (p && p.enabled)
            out.push([p.segments.map(s => s.key).join(" "), "preset"]);
        const c = charge(snap, limits);
        if (c && c.button.enabled)
            out.push(["F", toppingUp(snap) ? "cancel the top-up" : "100% once"]);
    }
    out.push(["Esc", "close"]);
    return out;
}

if (typeof module !== "undefined")
    module.exports = { PRESETS, initial, apply, healthy, helperLost, sent, unplugged, lidClosed, level, kind, pct, timeToLimit, clock, duration, bar, status, picker, charge, stats, figures, refusedText, view, key, hints };
