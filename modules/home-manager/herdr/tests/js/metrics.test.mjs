import { test } from "node:test";
import assert from "node:assert/strict";
import { parse, next, fresh, record, failed, due, age, figures, level, percent, tooltip, critical, face, keep, FRESH, GONE, FAILS, RETRY } from "../../lib/metrics.js";

// herdr-metrics lines as the built sampler printed them, two runs a few
// seconds apart on each host.
const LINES = {
  worklaptop: [
    "90585232 63143942 12 25769803776 19357859840 2147483648 1216935363 17.30 1",
    "90586474 63144737 12 25769803776 18880806912 2147483648 1216935363 17.30 1",
  ],
  brightfalls: [
    "317901996 257099337 16 31301435392 8056684544 38654701568 1689124864 2.71 0",
    "317905362 257102388 16 31301435392 8310059008 38654701568 1689124864 2.65 0",
  ],
  nexus: [
    "2702438062 1988209173 72 135043133440 16770334720 67521474560 1475440640 0.44 0",
    "2702453502 1988224441 72 135043133440 16766152704 67521474560 1475440640 0.40 0",
  ],
  "nightsprings-nixos": [
    "162427705 161402783 10 67204546560 3954753536 17179820032 0 0.07 0",
    "162429850 161404922 10 67204546560 3955720192 17179820032 0 0.06 0",
  ],
};

const two = (host, gap = 2000) => record(record(fresh("id"), LINES[host][0] + "\n", 1000), LINES[host][1] + "\n", 1000 + gap);

test("each host's line parses into the same nine fields", () => {
  assert.deepEqual(parse(LINES.brightfalls[0] + "\n"), {
    total: 317901996, idle: 257099337, ncpu: 16, memTotal: 31301435392, memUsed: 8056684544,
    swapTotal: 38654701568, swapUsed: 1689124864, load1: 2.71, pressure: 0,
  });
  for (const [host, lines] of Object.entries(LINES)) for (const l of lines) assert.equal(Object.keys(parse(l)).length, 9, host);
  assert.equal(parse(LINES.worklaptop[0]).pressure, 1);
});

test("anything but nine numbers is a parse error", () => {
  for (const bad of ["", "1 2 3", LINES.nexus[0] + " 7", LINES.nexus[0].replace("0.44", "x"), "1 2 0 4 5 6 7 8 0", "1 2 3 0 5 6 7 8 0"]) {
    assert.throws(() => parse(bad), /parse error/, JSON.stringify(bad));
  }
});

test("CPU % is the busy share of the ticks between two samples", () => {
  const cpu = (host) => figures(two(host)).cpu;
  // Δtotal 1242, Δidle 795; `top -l 2` said 36.3 % busy over the same second.
  assert.equal(cpu("worklaptop").toFixed(1), "36.0");
  assert.equal(cpu("brightfalls").toFixed(1), "9.4");
  assert.equal(cpu("nexus").toFixed(1), "1.1");
  assert.equal(cpu("nightsprings-nixos").toFixed(1), "0.3");
});

test("no CPU % without a usable baseline: none yet, too old, or counters that went backwards", () => {
  const s = parse(LINES.brightfalls[1]);
  assert.equal(next(null, s, 0).cpu, null);
  const base = { total: 317901996, idle: 257099337, at: 0 };
  assert.ok(next(base, s, GONE).cpu > 0);
  assert.equal(next(base, s, GONE + 1).cpu, null);
  // A reboot or a wrapped counter.
  assert.equal(next({ ...base, total: s.total + 1 }, s, 10).cpu, null);
  assert.equal(next({ ...base, idle: s.idle + 1 }, s, 10).cpu, null);
  // More idle than total: not a pair of samples of one machine.
  assert.equal(next({ total: s.total - 10, idle: s.idle - 20, at: 0 }, s, 10).cpu, null);
  // The baseline moves on either way.
  assert.deepEqual(next(base, s, 10).base, { total: s.total, idle: s.idle, at: 10 });
});

test("a record: RAM from the first sample, CPU from the second, reset by a bad pair", () => {
  const one = record(fresh("id"), LINES.brightfalls[0], 1000);
  assert.equal(figures(one).cpu, null);
  assert.equal(figures(one).ram.toFixed(1), "25.7");
  const r = two("brightfalls");
  assert.equal(r.cpus.length, 1);
  // Counters back to the first line: a reboot. CPU starts over; RAM stays.
  const back = record(r, LINES.brightfalls[0], 5000);
  assert.deepEqual(back.cpus, []);
  assert.equal(figures(back).cpu, null);
  // A failed run keeps the last sample and counts.
  const bad = record(r, "oops", 6000);
  assert.equal(bad.fails, 1);
  assert.equal(bad.reason, "parse error");
  assert.equal(bad.sample, r.sample);
  assert.equal(record(bad, LINES.brightfalls[1], 7000).fails, 0);
});

test("the CPU level goes by the mean of the last two figures", () => {
  let r = fresh("id");
  r = record(r, "0 0 4 100 10 0 0 1 0", 0);
  r = record(r, "100 0 4 100 10 0 0 1 0", 5000); // 100 %
  assert.equal(level("cpu", figures(r).cpuMean), "critical");
  r = record(r, "200 90 4 100 10 0 0 1 0", 10000); // 10 %
  assert.equal(figures(r).cpu, 10);
  assert.equal(figures(r).cpuMean, 55);
  assert.equal(level("cpu", figures(r).cpuMean), "normal");
});

test("levels: CPU 80/95, Linux RAM 80/92, macOS RAM by pressure only", () => {
  assert.deepEqual([79.9, 80, 94.9, 95].map((p) => level("cpu", p)), ["normal", "caution", "caution", "critical"]);
  assert.deepEqual([79.9, 80, 91.9, 92].map((p) => level("ram", p)), ["normal", "caution", "caution", "critical"]);
  assert.deepEqual([1, 2, 4].map((p) => level("ram", 99, p)), ["normal", "caution", "critical"]);
  assert.equal(level("ram", 10, 4), "critical");
});

test("age bands: none, fresh, stale, gone", () => {
  const r = record(fresh("id"), LINES.nexus[0], 0);
  assert.equal(age(undefined, 0), "none");
  assert.equal(age(fresh("id"), 0), "none");
  assert.equal(age(r, FRESH), "fresh");
  assert.equal(age(r, FRESH + 1), "stale");
  assert.equal(age(r, GONE), "stale");
  assert.equal(age(r, GONE + 1), "gone");
});

test("percent: whole, within 0-100, a dash for none", () => {
  assert.deepEqual([null, 0.4, 36.04, 99.6, 153].map(percent), ["—", "0%", "36%", "100%", "100%"]);
});

test("after FAILS failures in a row a machine is tried once every RETRY", () => {
  let r = fresh("id");
  for (let i = 0; i < FAILS; i++) {
    assert.equal(due(r, 1000), true);
    r = failed(r, "exit 127", 1000);
  }
  assert.equal(due(r, 1000 + RETRY - 1), false);
  assert.equal(due(r, 1000 + RETRY), true);
  assert.equal(due({ ...fresh("id"), busy: true }, 0), false);
  assert.equal(due(undefined, 0), true);
});

test("the tooltip: Linux, with cores, load, GiB and swap", () => {
  const r = two("brightfalls");
  const at = new Date(3000);
  const hms = [at.getHours(), at.getMinutes(), at.getSeconds()].map((n) => String(n).padStart(2, "0")).join(":");
  assert.equal(tooltip({ label: "BrightFalls", status: "Connected", r, machine: { state: "connected" }, version: "0.1.21", now: 4000 }), [
    "BrightFalls · Connected",
    "CPU 9% of 16 cores · load 2.65",
    "RAM 7.7 / 29.2 GiB (27%)",
    "Swap 1.6 / 36.0 GiB",
    `hc 0.1.21 · sampled at ${hms}`,
  ].join("\n"));
});

test("the tooltip: macOS pressure, a first sample, no swap, stale, high", () => {
  const mac = two("worklaptop");
  assert.match(tooltip({ label: "WorkLaptop", status: "This computer", r: mac, machine: null, version: "0.1.23", now: 4000 }),
    /^WorkLaptop · This computer\nCPU 36% of 12 cores · load 17.3\nRAM 17\.6 \/ 24\.0 GiB \(73%\) · pressure normal\nSwap 1\.1 \/ 2\.0 GiB\nhc 0\.1\.23 · sampled at /);
  const first = record(fresh("id"), LINES["nightsprings-nixos"][0], 0);
  const tip = tooltip({ label: "NightSprings-NixOS", status: "Connected", r: first, machine: { state: "connected" }, version: null, now: FRESH + 1 });
  assert.match(tip, /\nCPU — \(next sample in 5 s\) · 10 cores · load 0.07\n/);
  assert.match(tip, /\nSwap 0\.0 \/ 16\.0 GiB\n/);
  assert.match(tip, /\(stale\)$/);
  const noSwap = record(fresh("id"), "0 0 1 100 95 0 0 1 4", 0);
  const busy = tooltip({ label: "X", status: "Connected", r: noSwap, machine: { state: "connected" }, version: null, now: 0 });
  assert.match(busy, /\nCPU — \(next sample in 5 s\) · 1 core · /);
  assert.match(busy, /pressure critical — high\nNo swap\n/);
});

test("the tooltip with no numbers: why metrics or the machine are unavailable", () => {
  const missing = failed(fresh("id"), "cannot start herdr-metrics: No such file or directory (os error 2)", 0);
  assert.equal(tooltip({ label: "Nexus", status: "Connected", r: missing, machine: { state: "connected" }, version: "0.1.21", now: 0 }),
    "Nexus · Connected\nMetrics unavailable: cannot start herdr-metrics: No such file or directory (os error 2)\nhc 0.1.21");
  // A sample older than GONE says why too.
  const old = failed(record(fresh("id"), LINES.nexus[0], 0), "exit 1", GONE);
  assert.equal(tooltip({ label: "Nexus", status: "Connected", r: old, machine: { state: "connected" }, version: null, now: GONE + 1 }),
    "Nexus · Connected\nMetrics unavailable: exit 1");
  const now = new Date(2026, 11, 14, 15, 0).getTime();
  const away = { state: "unreachable", since_ms: new Date(2026, 11, 14, 14, 3).getTime(), why: "cannot reach nightsprings: ssh: connect … Operation timed out" };
  assert.equal(tooltip({ label: "NightSprings", status: "Unreachable", r: undefined, machine: away, version: "0.1.21", now }),
    "NightSprings · Unreachable since 14:03\ncannot reach nightsprings: ssh: connect … Operation timed out\nhc 0.1.21");
  assert.match(tooltip({ label: "N", status: "Asleep", r: undefined, machine: { ...away, state: "asleep", since_ms: now - 3 * 86400000 }, version: null, now }), /^N · Asleep for 3d\n/);
});

test("critical: only a fresh sample, either meter", () => {
  let r = record(record(fresh("id"), "0 0 4 100 10 0 0 1 0", 0), "100 0 4 100 10 0 0 1 0", 1000);
  assert.equal(critical(r, 1000), true);
  assert.equal(critical(r, 1000 + FRESH + 1), false);
  assert.equal(critical(record(fresh("id"), "0 0 4 100 95 0 0 1 0", 0), 0), true);
  assert.equal(critical(record(fresh("id"), "0 0 4 100 99 0 0 1 1", 0), 0), false);
  assert.equal(critical(undefined, 0), false);
});

test("face changes only with what the heading draws", () => {
  const r = record(record(fresh("id"), "0 0 4 1000 100 50 0 1 0", 0), "100 90 4 1000 100 50 0 1 0", 1000);
  // Same CPU and RAM %, more swap: only the tooltip differs.
  assert.equal(face(r, 1000), face(record(r, "200 180 4 1000 101 50 9 1 0", 2000), 2000));
  assert.notEqual(face(r, 1000), face(record(r, "300 180 4 1000 101 50 9 1 0", 2000), 2000));
  assert.notEqual(face(r, 1000), face(r, 1000 + FRESH + 1));
  assert.notEqual(face(fresh("id"), 0), face(failed(fresh("id"), "exit 1", 0), 0));
});

test("keep: this computer's record, and connected machines' under the same id", () => {
  const m = { local: fresh(undefined), nexus: fresh("a"), brightfalls: fresh("b"), gone: fresh("c") };
  const kept = keep(m, [{ name: "nexus", state: "connected", id: "a" }, { name: "brightfalls", state: "connected", id: "B" }]);
  assert.deepEqual(Object.keys(kept), ["local", "nexus"]);
  assert.deepEqual(Object.keys(keep(m, [{ name: "nexus", state: "unreachable", id: "a" }])), ["local"]);
});
