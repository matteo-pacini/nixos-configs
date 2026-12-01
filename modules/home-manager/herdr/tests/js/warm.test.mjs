import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { KEEP, warmth, setWarm, newWarmFailures, descendants, branch } from "../../lib/warm.js";

const NOW = 1795038000000;
// Labels as claude-statusline sets them, with `minutes` of cache left.
const labels = (minutes, more = {}) => ({
  "agent.cache_until": String(NOW / 1000 + minutes * 60), "agent.cache_ttl": "1h", ...more,
});
const on = (minutes, more = {}) => labels(minutes, { [KEEP]: "1", ...more });
const show = (l, status = "idle") => {
  const w = warmth(l, status, NOW);
  return w && `${w.kind}: ${w.text}`;
};

test("warmth: no switch on a terminal that reports no cache", () => {
  assert.equal(warmth(undefined, "idle", NOW), null);
  assert.equal(warmth({ "agent.model": "Fable 5.2" }, "idle", NOW), null);
});

test("warmth: off, by the cache's lifetime", () => {
  assert.deepEqual(warmth(labels(52), "idle", NOW), { on: false, kind: "off", text: "Keep cache warm", tip: "" });
  assert.deepEqual(warmth(labels(3, { "agent.cache_ttl": "5m" }), "idle", NOW),
    { on: false, kind: "short", text: "Keep cache warm", tip: "This session's cache lasts 5 minutes." });
});

test("warmth: on and idle counts the cache down", () => {
  assert.deepEqual(warmth(on(52), "idle", NOW),
    { on: true, kind: "warm", text: "Warm · 52m", tip: "Refreshed every 25 idle minutes. Click to stop." });
  assert.equal(show(on(52), "done"), "warm: Warm · 52m");
  assert.equal(show(on(0.5)), "warm: Warm · <1m");
  assert.equal(show({ [KEEP]: "1" }), "warm: Warm", "before the first response there is no expiry");
});

test("warmth: on, by what the agent and the service are doing", () => {
  assert.equal(show(on(52), "working"), "working: Warm");
  assert.equal(show(on(-5), "working"), "working: Warm", "a working agent's cache isn't cold");
  assert.equal(show(on(8, { "agent.warm_state": "refreshing" })), "refreshing: Refreshing");
  assert.equal(show(on(38), "blocked"), "paused: Warm paused · 38m");
  assert.equal(warmth(on(38), "blocked", NOW).tip, "Paused while it needs you.");
  assert.equal(show(on(3, { "agent.cache_ttl": "5m" })), "paused: Warm paused · 3m");
  assert.equal(warmth(on(3, { "agent.cache_ttl": "5m" }), "idle", NOW).tip, "This session's cache lasts 5 minutes.");
});

test("warmth: cold once the cache has expired, blocked or not", () => {
  assert.equal(show(on(-1)), "cold: Cache cold");
  assert.equal(show(on(0)), "cold: Cache cold");
  assert.equal(show(on(-1), "blocked"), "cold: Cache cold");
  assert.equal(show(on(-1, { "agent.cache_until": "0" })), "cold: Cache cold", "the last response missed the cache");
  assert.equal(show(on(40, { "agent.warm_failed": "1795037000" })), "cold: Cache cold",
    "a refresh found it gone, whatever Claude Code still counts down to");
});

// A tree as terminals() gives it, cut to what lib/warm.js reads:
// t1 > t2 (Claude, warm) > t3 (zsh) > t4 (Claude, off)
// t1 > t5 (Claude, 5-minute cache)  t1 > t6 (opencode)  t1 > t7 (Claude, no
// answer yet)  t2 > t8 (ended)  t9 (another agent's, warm)  nexus/t10 under
// nexus/t11.
const claude = (address, parent, more = {}) => ({ address, parent, report: { app: "claude-code" }, state: "live", labels: labels(40, more) });
const TREE = [
  claude("t1", null, { [KEEP]: "1" }),
  claude("t2", "t1", { [KEEP]: "1" }),
  { address: "t3", parent: "t2", state: "live", labels: {} },
  claude("t4", "t3"),
  claude("t5", "t1", { "agent.cache_ttl": "5m" }),
  { address: "t6", parent: "t1", report: { app: "opencode" }, state: "live", labels: {} },
  { address: "t7", parent: "t1", report: { app: "claude-code" }, state: "live", labels: {} },
  { ...claude("t8", "t2", { [KEEP]: "1" }), state: "finished" },
  claude("t9", "t0", { [KEEP]: "1" }),
  claude("nexus/t10", "nexus/t11", { [KEEP]: "1" }),
  claude("nexus/t11", null),
];

test("descendants: live terminals at any depth, through any kind", () => {
  assert.deepEqual(descendants(TREE, "t1").map((k) => k.address), ["t2", "t5", "t6", "t7", "t3", "t4"]);
  assert.deepEqual(descendants(TREE, "t4"), []);
  assert.deepEqual(descendants(TREE, "nexus/t11").map((k) => k.address), ["nexus/t10"]);
  const loop = [{ address: "a", parent: "b", state: "live" }, { address: "b", parent: "a", state: "live" }];
  assert.deepEqual(descendants(loop, "a").map((k) => k.address), ["b"], "a loop ends");
});

test("branch: warm Claude Code sub-agents, and the ones a click would cover", () => {
  assert.deepEqual(branch(TREE, "t1"), { warm: 1, keepable: 3 }, "t2 warm; t2, t4, t7 keepable; t5 is 5-minute");
  assert.deepEqual(branch(TREE, "t4"), { warm: 0, keepable: 0 });
});

test("warmth: on, with warm sub-agents, '+N' and a tip that stops them all", () => {
  const five = { warm: 5, keepable: 5 };
  assert.deepEqual(warmth(on(52), "idle", NOW, five),
    { on: true, kind: "warm", text: "Warm · 52m · +5", tip: "Refreshed every 25 idle minutes, with its 5 sub-agents. Click to stop all." });
  assert.equal(warmth(on(52), "idle", NOW, { warm: 1, keepable: 1 }).tip,
    "Refreshed every 25 idle minutes, with its sub-agent. Click to stop all.");
  assert.equal(show(on(52), "working") + " | " + warmth(on(52), "working", NOW, five).text, "working: Warm | Warm · +5");
  assert.equal(warmth(on(8, { "agent.warm_state": "refreshing" }), "idle", NOW, five).text, "Refreshing · +5");
  assert.deepEqual(warmth(on(38), "blocked", NOW, five),
    { on: true, kind: "paused", text: "Warm paused · 38m · +5", tip: "Paused while it needs you. Its 5 sub-agents stay warm. Click to stop all." });
  assert.deepEqual(warmth(on(-1), "idle", NOW, { warm: 1, keepable: 1 }),
    { on: true, kind: "cold", text: "Cache cold · +1", tip: "Resumes at the agent's next turn. Its sub-agent stays warm. Click to stop all." });
  assert.equal(warmth(on(3, { "agent.cache_ttl": "5m" }), "idle", NOW, five).tip,
    "This session's cache lasts 5 minutes. Its 5 sub-agents stay warm. Click to stop all.");
  assert.deepEqual(warmth(on(52), "idle", NOW, { warm: 0, keepable: 4 }), warmth(on(52), "idle", NOW), "none warm, as today");
});

test("warmth: off, the tip says what a click covers", () => {
  assert.equal(warmth(labels(52), "idle", NOW, { warm: 0, keepable: 3 }).tip, "Keeps this agent and its 3 sub-agents warm.");
  assert.equal(warmth(labels(52), "idle", NOW, { warm: 0, keepable: 1 }).tip, "Keeps this agent and its sub-agent warm.");
  assert.equal(warmth(labels(52), "idle", NOW, { warm: 0, keepable: 0 }).tip, "");
  assert.equal(warmth(labels(3, { "agent.cache_ttl": "5m" }), "idle", NOW, { warm: 0, keepable: 3 }).tip,
    "This session's cache lasts 5 minutes.", "a click does nothing there");
});

const ok = () => ({ code: 0, stdout: "", stderr: "" });
const labelled = () => calls.filter(([n]) => n === "hc").map(([, a]) => a.join(" "));

test("setWarm: sets and removes the label, remote terminals too", async () => {
  mock({ hc: ok, terminals: () => [] });
  await setWarm("t7", true);
  await setWarm("nexus/t7", false);
  assert.deepEqual(labelled(), ["label t7 agent.keep_warm=1", "label nexus/t7 agent.keep_warm="]);
});

test("setWarm: on covers the Claude Code sub-agents a 1-hour cache can keep", async () => {
  mock({ hc: ok, terminals: () => TREE });
  await setWarm("t1", true);
  assert.deepEqual(labelled(), ["label t1 agent.keep_warm=1", "label t2 agent.keep_warm=1", "label t7 agent.keep_warm=1",
    "label t4 agent.keep_warm=1"], "not the 5-minute t5, opencode's t6, the shell t3, the ended t8 nor t9");
});

test("setWarm: off clears every sub-agent that has it", async () => {
  mock({ hc: ok, terminals: () => TREE });
  await setWarm("t1", false);
  assert.deepEqual(labelled(), ["label t1 agent.keep_warm=", "label t2 agent.keep_warm="]);
  mock({ hc: ok, terminals: () => TREE });
  await setWarm("nexus/t11", false);
  assert.deepEqual(labelled(), ["label nexus/t11 agent.keep_warm=", "label nexus/t10 agent.keep_warm="]);
});

test("setWarm: the calls go out together", async () => {
  let open = 0, most = 0;
  mock({ hc: async () => { most = Math.max(most, ++open); await new Promise((r) => setTimeout(r, 5)); open--; return ok(); }, terminals: () => TREE });
  await setWarm("t1", true);
  assert.equal(most, 4);
});

test("setWarm: a failure is shown", async () => {
  mock({ hc: () => ({ code: 1, stdout: "", stderr: "no such terminal" }), terminals: () => [], notify: () => "n1" });
  await setWarm("t7", true);
  assert.deepEqual(calls.at(-1), ["notify", { title: "Couldn't change keep cache warm", body: "no such terminal", level: "error" }]);
});

test("setWarm: failures in the branch make one notification; a sub-agent gone since is no failure", async () => {
  const notes = [];
  mock({
    hc: (a) => (a[1] === "t2" ? { code: 11, stderr: "finished" } : a[1] === "t1" ? ok() : { code: 1, stderr: "nexus unreachable" }),
    terminals: () => TREE,
    notify: (n) => notes.push(n),
  });
  await setWarm("t1", true);
  assert.deepEqual(notes, [{ title: "Couldn't change keep cache warm", body: "nexus unreachable", level: "error" }]);
  notes.length = 0;
  mock({ hc: (a) => (a[1] === "t1" ? { code: 11, stderr: "finished" } : ok()), terminals: () => TREE, notify: (n) => notes.push(n) });
  await setWarm("t1", true);
  assert.equal(notes.length, 1, "the switch's own terminal gone is a failure");
  mock({ hc: () => Promise.reject(new Error("core gone")), terminals: () => TREE, notify: (n) => notes.push(n) });
  await setWarm("t1", true);
  assert.equal(notes.at(-1).body, "core gone", "a call that throws is caught");
});

test("newWarmFailures: each failure once, a later one again", () => {
  const seen = {};
  const terms = [
    { address: "t1", labels: on(5) },
    { address: "t2", labels: on(5, { "agent.warm_failed": "1795037000" }) },
    { address: "nexus/t2", labels: on(5, { "agent.warm_failed": "1795037100" }) },
    { address: "t3" },
  ];
  assert.deepEqual(newWarmFailures(terms, seen).map((k) => k.address), ["t2", "nexus/t2"]);
  assert.deepEqual(newWarmFailures(terms, seen), []);
  assert.deepEqual(seen, { t2: "1795037000", "nexus/t2": "1795037100" });
  terms[1].labels["agent.warm_failed"] = "1795040000";
  assert.deepEqual(newWarmFailures(terms, seen).map((k) => k.address), ["t2"]);
});
