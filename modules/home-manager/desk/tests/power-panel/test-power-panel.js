// The power panel's library (quickshell/power/power.js) against desk-power
// lines hand-written in the helper's format in fixtures/ (one file per state
// of the panel) and inline snapshots.
// Run: node test-power-panel.js <directory holding power.js>
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const P = require(path.join(path.resolve(process.argv[2]), "power.js"));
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

const LIMITS = { low: 20, critical: 10 };
const fixture = name => {
    let st = P.initial();
    for (const line of fs.readFileSync(path.join(__dirname, "fixtures", name + ".jsonl"), "utf8").split("\n"))
        if (line.trim() !== "")
            st = P.apply(st, JSON.parse(line));
    return st;
};
// 01-battery's snapshot with `changes` over it.
const snapWith = changes => Object.assign({}, fixture("01-battery").snap, changes);

t("each fixture's kind", () => {
    const want = {
        "01-battery": "battery",
        "01b-estimating": "battery",
        "02-low": "low",
        "03-critical": "critical",
        "04-charging": "charging",
        "05-limited": "held",
        "06-topping-up": "topup",
        "07-full": "full",
        "08-ac-desktop": "held"
    };
    for (const [name, kind] of Object.entries(want))
        assert.equal(P.kind(fixture(name).snap, LIMITS), kind, name);
});

t("bar: on battery shows the time, colours by level", () => {
    const b = P.bar(fixture("01-battery"), LIMITS);
    assert.deepEqual(b, { known: true, fill: 0.64, fillTone: "fg", bolt: false, tick: 0.8, tickDashed: false, text: "64%", textTone: "fg", time: "4:10", timeTone: "soft" });
    assert.equal(P.bar(fixture("01b-estimating"), LIMITS).time, "");
    const low = P.bar(fixture("02-low"), LIMITS);
    assert.deepEqual([low.fillTone, low.textTone, low.time, low.timeTone], ["orange", "orange", "0:52", "orange"]);
    const crit = P.bar(fixture("03-critical"), LIMITS);
    assert.deepEqual([crit.fillTone, crit.textTone, crit.time, crit.timeTone], ["red", "red", "0:14", "red"]);
});

t("bar: on AC no time; bolt only while charging; dashed tick only while topping up", () => {
    const chg = P.bar(fixture("04-charging"), LIMITS);
    assert.deepEqual([chg.fillTone, chg.bolt, chg.time, chg.tickDashed], ["green", true, "", false]);
    const held = P.bar(fixture("05-limited"), LIMITS);
    assert.deepEqual([held.fillTone, held.bolt, held.textTone, held.text], ["dim", false, "soft", "80%"]);
    const top = P.bar(fixture("06-topping-up"), LIMITS);
    assert.deepEqual([top.fillTone, top.bolt, top.tickDashed], ["cyan", true, true]);
    const full = P.bar(fixture("07-full"), LIMITS);
    assert.deepEqual([full.fillTone, full.text, full.textTone, full.tickDashed], ["green", "100%", "soft", false]);
});

t("bar: no tick without a charge limit; dim before any reading and on an error", () => {
    assert.equal(P.bar(P.apply(P.initial(), snapWith({ thresholdSupported: false })), LIMITS).tick, -1);
    for (const st of [P.initial(), fixture("09-no-battery"), P.helperLost(fixture("01-battery"), "stopped")]) {
        const b = P.bar(st, LIMITS);
        assert.deepEqual([b.known, b.text, b.textTone, b.fill], [false, "–%", "dim", 0]);
    }
});

t("low and critical: both sides of the host's limits, on battery only", () => {
    const at = (percent, onBattery) => P.level(snapWith({ percent, onBattery }), LIMITS);
    assert.equal(at(20.4, true), "low");
    assert.equal(at(20.6, true), "normal");
    assert.equal(at(10.4, true), "critical");
    assert.equal(at(10.6, true), "low");
    assert.equal(at(5, false), "normal");
    // Without host limits, only UPower's level counts.
    assert.equal(P.level(snapWith({ percent: 5 }), {}), "normal");
});

t("low and critical: UPower's warning level wins over the percent", () => {
    assert.equal(P.level(snapWith({ percent: 50, warningLevel: "low" }), LIMITS), "low");
    assert.equal(P.level(snapWith({ percent: 50, warningLevel: "critical" }), LIMITS), "critical");
    assert.equal(P.level(snapWith({ percent: 50, warningLevel: "action" }), LIMITS), "critical");
    assert.equal(P.level(snapWith({ percent: 50, warningLevel: "discharging" }), LIMITS), "normal");
});

t("times", () => {
    assert.equal(P.clock(15000), "4:10");
    assert.equal(P.clock(59), "0:01");
    assert.equal(P.duration(15000), "4 h 10 min");
    assert.equal(P.duration(7200), "2 h");
    assert.equal(P.duration(3120), "52 min");
    assert.equal(P.duration(20), "under a minute");
});

t("status lines", () => {
    const s = name => P.view(fixture(name), LIMITS).status;
    assert.equal(s("01-battery"), "On battery · about 4 h 10 min left");
    assert.equal(s("01b-estimating"), "On battery · estimating the time left");
    assert.equal(s("02-low"), "On battery, low · about 52 min left");
    // 55 min to 100% from 46%: 34 of the 54 points left are to the limit.
    assert.equal(s("04-charging"), "Charging to the 80% limit · about 35 min");
    assert.equal(s("05-limited"), "Plugged in · held at the 80% limit");
    assert.equal(s("06-topping-up"), "Plugged in · topping up to 100%");
    assert.equal(s("07-full"), "Plugged in · full");
});

t("time to the limit: TimeToFull scaled from the unrounded percent", () => {
    const charging = changes => Object.assign({}, fixture("04-charging").snap, changes);
    assert.equal(P.timeToLimit(charging({})), Math.round(3300 * 34 / 54));
    assert.equal(P.timeToLimit(charging({ percent: 79.76, timeToFull: 6000 })), Math.round(6000 * 0.24 / 20.24));
    assert.equal(P.timeToLimit(charging({ percent: 80 })), 0);
    assert.equal(P.timeToLimit(charging({ percent: 85 })), 0);
    assert.equal(P.timeToLimit(charging({ percent: 100, endThreshold: 100 })), 0);
    assert.equal(P.timeToLimit(charging({ timeToFull: 0 })), 0);
    const st = snap => P.status(snap, LIMITS);
    assert.equal(st(charging({ percent: 80 })), "Charging to the 80% limit");
    // With the limit off, TimeToFull is the time to 100% already.
    assert.equal(st(charging({ limited: false, thresholdSupported: false })), "Charging · about 55 min");
});

t("percent: the driver's capacity over UPower's when sent", () => {
    const held = changes => Object.assign({}, fixture("05-limited").snap, changes);
    assert.equal(P.pct(held({ percent: 79.76, sysfsCapacity: 80 })), 80);
    assert.equal(P.pct(held({ percent: 79.4 })), 79);
    assert.equal(P.pct(held({ percent: 79.4, sysfsCapacity: 80 })), 80);
    assert.equal(P.pct(held({ percent: 80.4, sysfsCapacity: 79 })), 79);
    assert.equal(P.pct(held({ percent: 79.4, sysfsCapacity: null })), 79);
    const b = P.bar({ snap: held({ percent: 79.4, sysfsCapacity: 80 }) }, LIMITS);
    assert.deepEqual([b.text, b.fill], ["80%", 0.8]);
});

t("picker: enabled on battery, greyed and ringed on AC with the strip", () => {
    const bat = P.picker(fixture("01-battery").snap);
    assert.deepEqual(bat.segments.map(s => [s.label, s.key, s.active]), [["Efficient", "1", false], ["Balanced", "2", true], ["Performance", "3", false]]);
    assert.deepEqual([bat.enabled, bat.ringed, bat.strip], [true, false, ""]);
    const ac = P.picker(fixture("08-ac-desktop").snap);
    assert.deepEqual([ac.enabled, ac.ringed], [false, true]);
    assert.equal(ac.strip, "On AC: desktop mode. Performance applies when you unplug.");
    assert.equal(P.picker(snapWith({ profile: null, profiles: [] })), null);
    assert.deepEqual(P.picker(snapWith({ profiles: ["power-saver", "balanced"] })).segments.map(s => s.label), ["Efficient", "Balanced"]);
    // Keys follow the shown order, not the preset.
    assert.deepEqual(P.picker(snapWith({ profiles: ["balanced", "performance"] })).segments.map(s => [s.label, s.key]), [["Balanced", "1"], ["Performance", "2"]]);
});

t("picker: the host's presets", () => {
    const TWO = Object.assign({ presets: ["power-saver", "balanced"] }, LIMITS);
    const seg = snap => P.picker(snap, TWO).segments.map(s => [s.label, s.key, s.active]);
    assert.deepEqual(seg(snapWith({})), [["Efficient", "1", false], ["Balanced", "2", true]]);
    // Shown only where the service offers it too.
    assert.deepEqual(seg(snapWith({ profiles: ["balanced", "performance"] })), [["Balanced", "1", true]]);
    // An active profile the host leaves out shows as the nearest shown one.
    assert.deepEqual(seg(snapWith({ profile: "performance" })), [["Efficient", "1", false], ["Balanced", "2", true]]);
    assert.equal(P.picker(fixture("08-ac-desktop").snap, TWO).strip, "On AC: desktop mode. Balanced applies when you unplug.");
    // A tie goes to the earlier preset.
    const ends = { presets: ["power-saver", "performance"] };
    assert.deepEqual(P.picker(snapWith({}), ends).segments.map(s => [s.label, s.active]), [["Efficient", true], ["Performance", false]]);
    // The list's own order does not matter; an unknown active profile marks none.
    assert.deepEqual(P.picker(snapWith({ profile: "custom" }), { presets: ["balanced", "power-saver"] }).segments.map(s => [s.label, s.active]), [["Efficient", false], ["Balanced", false]]);
    assert.deepEqual(P.picker(snapWith({ profiles: ["performance"] }), TWO).segments, []);
});

t("charge button: idle and held, on battery, topping up, done, refused", () => {
    const c = name => P.charge(fixture(name).snap, LIMITS);
    assert.deepEqual(c("05-limited").button, { label: "Charge to 100% once", key: "F", enabled: true });
    assert.equal(c("05-limited").strip, null);
    assert.equal(c("05-limited").limit, "80% · charging restarts under 75%");
    assert.deepEqual(c("01-battery").button, { label: "Plug in to charge to 100% once", key: "", enabled: false });
    const top = c("06-topping-up");
    assert.deepEqual(top.button, { label: "Cancel", key: "F", enabled: true });
    assert.deepEqual(top.strip, { text: "Topping up to 100% · 87% · about 25 min to full", tone: "cyan" });
    assert.deepEqual(top.meter, { fill: 0.87, fillTone: "dim", tick: 0.8, from: 0.8 });
    const done = c("07-full");
    assert.equal(done.button.enabled, false);
    assert.equal(done.strip.text, "Charged to 100%. The 80% limit is back on; charging resumes below 75%.");
    assert.equal(P.charge(snapWith({ onBattery: false, state: "pending-charge", percent: 92 }), LIMITS).strip.text, "At 92%, above the 80% limit; charging resumes below 75%.");
    assert.equal(P.charge(snapWith({ thresholdSupported: false }), LIMITS), null);
    const refused = P.view(fixture("11-call-refused"), LIMITS);
    assert.equal(refused.refused, "Could not start the top-up: org.freedesktop.DBus.Error.AccessDenied: Not authorized");
    assert.equal(refused.charge.button.enabled, true);
    assert.equal(P.sent(fixture("11-call-refused")).refused, null);
    // A later snapshot does not hide the refusal.
    assert.notEqual(P.apply(fixture("11-call-refused"), fixture("05-limited").snap).refused, null);
});

t("figures: the grid's cells, label then value", () => {
    assert.deepEqual(P.view(fixture("05-limited"), LIMITS).figures, ["limit", "80% · charging restarts under 75%", "capacity", "82.9 Wh of 99.1 Wh · 84%", "cycles", "182"]);
    assert.deepEqual(P.view(fixture("01-battery"), LIMITS).figures.slice(2), ["capacity", "82.9 Wh of 99.1 Wh · 84%", "cycles", "182"]);
    assert.deepEqual(P.view({ ...fixture("01-battery"), snap: snapWith({ thresholdSupported: false, cycles: -1, energyFull: 0, energyFullDesign: 0 }) }, LIMITS).figures, []);
});

t("capacity: Wh to one decimal, the percent their ratio, whole", () => {
    const cap = changes => P.stats(snapWith(changes)).find(r => r[0] === "capacity");
    // NightSprings' battery on 2026-11-30: 83.49% rounds down.
    assert.deepEqual(cap({ energyFull: 82.75, energyFullDesign: 99.11 }), ["capacity", "82.8 Wh of 99.1 Wh · 83%"]);
    assert.deepEqual(cap({ energyFull: 83.0262, energyFullDesign: 99.1116 }), ["capacity", "83.0 Wh of 99.1 Wh · 84%"]);
    // Not UPower's Capacity: the percent follows the two Wh shown.
    assert.deepEqual(cap({ energyFull: 49.5, energyFullDesign: 99, capacity: 83.6 }), ["capacity", "49.5 Wh of 99.0 Wh · 50%"]);
    // Above design, as a new cell can read: shown as it is.
    assert.deepEqual(cap({ energyFull: 100.4, energyFullDesign: 99.11 }), ["capacity", "100.4 Wh of 99.1 Wh · 101%"]);
});

t("capacity: left out unless both Wh are known", () => {
    const labels = changes => P.stats(snapWith(changes)).map(r => r[0]);
    assert.deepEqual(labels({}), ["capacity", "cycles"]);
    assert.deepEqual(labels({ energyFull: 0 }), ["cycles"]);
    assert.deepEqual(labels({ energyFullDesign: 0 }), ["cycles"]);
    assert.deepEqual(labels({ energyFull: undefined, energyFullDesign: undefined }), ["cycles"]);
    assert.deepEqual(labels({ energyFull: "82.75" }), ["cycles"]);
    assert.deepEqual(labels({ energyFull: 0, energyFullDesign: 0, cycles: -1 }), []);
    // A helper older than the energy fields: its health figure is not shown alone.
    const old = snapWith({});
    delete old.energyFull;
    delete old.energyFullDesign;
    assert.deepEqual(P.stats(old), [["cycles", "182"]]);
});

t("capacity: every fixture with a battery carries it", () => {
    for (const name of ["01-battery", "01b-estimating", "02-low", "03-critical", "04-charging", "05-limited", "06-topping-up", "07-full", "08-ac-desktop", "11-call-refused"])
        assert.deepEqual(P.stats(fixture(name).snap)[0], ["capacity", "82.9 Wh of 99.1 Wh · 84%"], name);
});

t("keys", () => {
    const k = (name, key, repeat) => P.key(fixture(name), LIMITS, key, repeat ?? false);
    assert.deepEqual(k("05-limited", "F"), { kind: "send", cmd: "topup on" });
    assert.deepEqual(k("06-topping-up", "F"), { kind: "send", cmd: "topup off" });
    assert.deepEqual(k("05-limited", "F", true), { kind: "none", cmd: "" });
    assert.equal(k("01-battery", "F").kind, "none");
    assert.equal(k("07-full", "F").kind, "none");
    assert.deepEqual(k("01-battery", "1"), { kind: "send", cmd: "profile power-saver" });
    assert.deepEqual(k("01-battery", "3"), { kind: "send", cmd: "profile performance" });
    assert.equal(k("01-battery", "2").kind, "none");
    assert.equal(k("08-ac-desktop", "1").kind, "none");
    assert.deepEqual(k("01-battery", "Esc"), { kind: "close", cmd: "" });
    assert.equal(P.key(P.helperLost(P.initial(), "missing"), LIMITS, "F", false).kind, "none");
    assert.equal(P.key(P.helperLost(P.initial(), "missing"), LIMITS, "Esc", false).kind, "close");
});

t("keys: the host's presets", () => {
    const TWO = Object.assign({ presets: ["power-saver", "balanced"] }, LIMITS);
    const on = profile => ({ helper: "running", snap: snapWith({ profile }), refused: null });
    assert.deepEqual(P.key(on("balanced"), TWO, "1", false), { kind: "send", cmd: "profile power-saver" });
    assert.equal(P.key(on("balanced"), TWO, "2", false).kind, "none");
    assert.deepEqual(P.key(on("power-saver"), TWO, "2", false), { kind: "send", cmd: "profile balanced" });
    assert.equal(P.key(on("power-saver"), TWO, "3", false).kind, "none");
    // Performance shows as Balanced: its key (or a click) sets balanced for real.
    assert.deepEqual(P.key(on("performance"), TWO, "2", false), { kind: "send", cmd: "profile balanced" });
    assert.equal(P.key(on("performance"), TWO, "2", true).kind, "none");
    assert.deepEqual(P.key(on("performance"), TWO, "1", false), { kind: "send", cmd: "profile power-saver" });
    assert.deepEqual(P.hints(on("balanced"), TWO), [["1 2", "preset"], ["Esc", "close"]]);
    // Keys follow the shown order when the service offers fewer presets.
    const noSaver = { helper: "running", snap: snapWith({ profile: "balanced", profiles: ["balanced", "performance"] }), refused: null };
    assert.deepEqual(P.key(noSaver, LIMITS, "2", false), { kind: "send", cmd: "profile performance" });
    assert.equal(P.key(noSaver, LIMITS, "3", false).kind, "none");
});

t("hints: only the keys that act", () => {
    assert.deepEqual(P.hints(fixture("01-battery"), LIMITS), [["1 2 3", "preset"], ["Esc", "close"]]);
    assert.deepEqual(P.hints(fixture("05-limited"), LIMITS), [["F", "100% once"], ["Esc", "close"]]);
    assert.deepEqual(P.hints(fixture("06-topping-up"), LIMITS), [["F", "cancel the top-up"], ["Esc", "close"]]);
    assert.deepEqual(P.hints(fixture("07-full"), LIMITS), [["Esc", "close"]]);
});

t("helper missing, stopped, error, healthy", () => {
    assert.equal(P.view(P.helperLost(P.initial(), "missing"), LIMITS).single, "The power helper is not installed (desk-power is not on PATH).");
    assert.equal(P.view(P.helperLost(P.initial(), "stopped"), LIMITS).single, "The power helper stopped; starting it again.");
    assert.equal(P.view(fixture("09-no-battery"), LIMITS).single, "No battery reading: UPower lists no battery");
    assert.equal(P.view(P.initial(), LIMITS).single, "Waiting for the power helper…");
    assert.equal(P.view(fixture("01-battery"), LIMITS).single, "");
    assert.equal(P.healthy({ ok: true }), true);
    assert.equal(P.healthy({ ok: false }), false);
    assert.equal(P.healthy({ event: "error" }), false);
});

t("unplugged: only an AC to battery edge between two snapshots", () => {
    const ac = fixture("04-charging").snap;
    const battery = fixture("01-battery").snap;
    assert.equal(ac.onBattery, false);
    assert.equal(battery.onBattery, true);
    assert.equal(P.unplugged(ac, battery), true);
    assert.equal(P.unplugged(battery, ac), false, "plugged in");
    assert.equal(P.unplugged(battery, battery), false, "still on battery");
    assert.equal(P.unplugged(ac, ac), false, "still on AC");
    assert.equal(P.unplugged(null, battery), false, "the first snapshot");
    assert.equal(P.unplugged(undefined, battery), false, "no snapshot before");
    assert.equal(P.unplugged(ac, null), false, "an error line or the helper lost");
    // A restart: helperLost and the new helper's first line repeat the state.
    let st = P.apply(P.initial(), ac);
    st = P.helperLost(st, "stopped");
    assert.equal(P.unplugged(st.snap, P.apply(st, battery).snap), false, "first line after a restart");
    // An error event keeps the snapshot.
    st = P.apply(P.initial(), battery);
    assert.equal(P.unplugged(st.snap, P.apply(st, { event: "error", cmd: "x", message: "y" }).snap), false, "an error event");
    // Through apply(), as PowerShared runs it.
    st = P.apply(P.initial(), ac);
    assert.equal(P.unplugged(st.snap, P.apply(st, battery).snap), true, "through apply()");
});

t("lidClosed: busctl's answer", () => {
    assert.equal(P.lidClosed("b true\n"), true);
    assert.equal(P.lidClosed("b false\n"), false);
    assert.equal(P.lidClosed(""), false);
    assert.equal(P.lidClosed(undefined), false);
});

console.log(`ok: ${n} groups`);
