import { test } from "node:test";
import assert from "node:assert/strict";
import { endPlan, endHeight, parseSubagents, quitHint, kidStatus } from "../../lib/end.js";

// agents() and terminals() entries, cut to what endPlan reads and a few
// fields beside. Shapes as herdr gives them: AgentInfo, and `hc ls --json`
// with `report` and `labels`.
const agent = (address, status, more = {}) => ({
  address, pane: `p_${address}`, space: "sp1", tab: "tb1", status, app: "claude-code",
  program: { key: "claude", name: "Claude Code", agent: true }, title: "✳ Claude Code", ...more,
});
const term = (address, more = {}) => ({
  address, state: "live", argv: ["zsh"], report: { app: "claude-code" }, status: "idle", labels: {}, ...more,
});
const LEAD = { name: "tree-lead", labels: { "claude.session": "4f1c2e9a" } };
const plan = (verb, agents, terms, address = "t1q6") => endPlan({ verb, address, agents, terms });
const texts = (p) => p.lines.map((l) => [l.text, l.tone]);

test("endPlan: quit a working agent", () => {
  const p = plan("quit", [agent("t1q6", "working")], [term("t1q6", LEAD)]);
  assert.deepEqual([p.ask, p.title, p.primary, p.app, p.addr, p.machine, p.name], [true, "Quit tree-lead?", "Quit", "Claude Code", "t1q6", "this computer", "tree-lead"]);
  assert.deepEqual(texts(p), [["It is working. Quitting stops its turn first.", "caution"], ["Its terminal stays, at the shell.", "muted"]]);
});

test("endPlan: close a working agent says how to resume it", () => {
  const p = plan("close", [agent("t1q6", "working")], [term("t1q6", LEAD)]);
  assert.deepEqual([p.title, p.primary], ["Close tree-lead?", "Close"]);
  assert.deepEqual(texts(p), [["It is working. Closing stops it mid-turn.", "caution"],
    ["Its terminal ends. This still opens the session:", "muted"]]);
  assert.equal(p.lines[1].cmd, "claude --resume 4f1c2e9a");
  const noSession = plan("close", [agent("t1q6", "idle")], [term("t1q6", { name: "tree-lead" })]);
  assert.deepEqual(noSession.lines, [{ text: "Its terminal ends.", tone: "muted" }]);
});

test("endPlan: an idle agent with nothing under it doesn't ask", () => {
  assert.equal(plan("quit", [agent("t1q6", "idle")], [term("t1q6", LEAD)]).ask, false);
  assert.equal(plan("close", [agent("t1q6", "done")], [term("t1q6", LEAD)]).ask, false, "done isn't working");
});

test("endPlan: Codex's quit stops its turn itself", () => {
  const p = plan("quit", [agent("t9b", "working", { app: "codex", program: { name: "Codex" } })],
    [term("t9b", { report: { app: "codex" }, labels: { "codex.session": "s1" } })], "t9b");
  assert.equal(p.app, "Codex");
  assert.deepEqual(p.lines[0], { text: "It is working. Quitting stops its turn.", tone: "caution" });
});

test("endPlan: one that needs you", () => {
  const ask = { "agent.ask": "Bash: nix build .#checks.x86_64-linux.herdr-js", "claude.session": "4f1c2e9a" };
  const p = plan("close", [agent("t1n8", "blocked")], [term("t1n8", { name: "e2e-sandbox", labels: ask })], "t1n8");
  assert.equal(p.ask, true);
  assert.deepEqual(texts(p), [["It needs you: Bash: nix build .#checks.x86_64-linux.herdr-js", "blocked"],
    ["Closing ends it without an answer.", "muted"], ["Its terminal ends. This still opens the session:", "muted"]]);
});

test("endPlan: kept warm, alone and with a warm sub-agent", () => {
  const warm = { name: "room-temp-analysis", labels: { "agent.keep_warm": "1", "claude.session": "4f1c2e9a" } };
  let p = plan("quit", [agent("t1q6", "idle")], [term("t1q6", warm)]);
  assert.equal(p.ask, true);
  assert.deepEqual(texts(p), [["Keep cache warm goes off.", "muted"], ["Its terminal stays, at the shell.", "muted"]]);
  p = plan("close", [agent("t1q6", "idle")], [term("t1q6", warm)]);
  assert.deepEqual(p.lines[0], { text: "Its cache is no longer kept warm.", tone: "muted" });
  p = plan("quit", [agent("t1q6", "idle")], [term("t1q6", warm), term("t1t1", { parent: "t1q6", name: "close-docs", labels: { "agent.keep_warm": "1" } })]);
  assert.deepEqual(p.lines[0], { text: "Keep cache warm goes off, here and on its sub-agents.", tone: "muted" });
  p = plan("quit", [agent("t1q6", "idle")], [term("t1q6", LEAD), term("t1t1", { parent: "t1q6", labels: { "agent.keep_warm": "1" } })]);
  assert.ok(!p.lines.some((l) => l.text.startsWith("Keep cache warm")), "only when the agent itself is warm");
});

test("endPlan: its sub-agents, depth first, as the tree shows them", () => {
  const terms = [
    term("t1q6", LEAD),
    term("t1t1", { parent: "t1q6", name: "close-docs", status: "working", labels: { "agent.keep_warm": "1" } }),
    term("t1t2", { parent: "t1t1", name: "docs-fetch", status: "done" }),
    term("t1t3", { parent: "t1q6", name: "naming", status: "error" }),
    term("t1t4", { parent: "t1q6", name: "old", state: "finished" }),
    term("t1t9", { parent: "t1x", name: "elsewhere" }),
  ];
  const p = plan("quit", [agent("t1q6", "idle")], terms);
  assert.equal(p.ask, true);
  assert.deepEqual(p.kids, [
    { address: "t1t1", name: "close-docs", status: "working", depth: 0, warm: true },
    { address: "t1t2", name: "docs-fetch", status: "idle", depth: 1, warm: false },
    { address: "t1t3", name: "naming", status: "blocked", depth: 0, warm: false },
  ]);
});

test("endPlan: Claude Code's own sub-agents", () => {
  const labels = { ...LEAD.labels, "agent.subagents": JSON.stringify([
    { description: "Find space anchor code", type: "Explore", status: "running" },
    { description: "Review lib/tree.js", type: "general-purpose", status: "idle" },
  ]) };
  const p = plan("quit", [agent("t1q6", "idle")], [term("t1q6", { name: "desk-lead", labels })]);
  assert.equal(p.ask, true);
  assert.deepEqual(p.inner.map((s) => s.description), ["Find space anchor code", "Review lib/tree.js"]);
});

test("endPlan: a sub-agent has no pane", () => {
  const terms = [term("t1q6", LEAD), term("t1t4", { parent: "t1q6", name: "naming", status: "error", labels: { "agent.ask": "Edit research/naming.md" } })];
  const p = plan("close", [agent("t1q6", "idle")], terms, "t1t4");
  assert.deepEqual(texts(p), [["It needs you: Edit research/naming.md", "blocked"], ["Closing ends it without an answer.", "muted"],
    ["Its terminal ends.", "muted"]]);
  assert.deepEqual([p.name, p.app], ["naming", "Claude Code"]);
});

test("endPlan: another machine", () => {
  const p = plan("quit", [agent("nexus/t4k", "working")], [term("nexus/t4k", { name: "nixpkgs-bump" })], "nexus/t4k");
  assert.deepEqual([p.addr, p.machine], ["nexus/t4k", "nexus"]);
});

test("endPlan: a floating shell ends too, and asks when something runs in it", () => {
  const float = (program) => term("t7", { title: "npm run dev", labels: { "workbench.float": "t1q6" }, program });
  const p = plan("close", [agent("t1q6", "idle")], [term("t1q6", LEAD), float({ shell: false, name: "node" })]);
  assert.equal(p.ask, true);
  assert.deepEqual(texts(p)[0], ["Its floating shell ends too: npm run dev.", "caution"]);
  const idle = plan("close", [agent("t1q6", "idle")], [term("t1q6", LEAD), float({ shell: true, name: "zsh" })]);
  assert.equal(idle.ask, false);
  assert.ok(!texts(idle).some(([l]) => l.includes("floating")));
});

test("endPlan: only the resume line carries a command", () => {
  const p = plan("close", [agent("t1q6", "blocked")], [term("t1q6", { labels: { "agent.keep_warm": "1", "claude.session": "s1" } })]);
  assert.deepEqual(p.lines.map((l) => l.cmd), [undefined, undefined, undefined, "claude --resume s1"]);
  const codex = plan("close", [agent("t9b", "idle", { app: "codex" })], [term("t9b", { report: { app: "codex" }, labels: { "codex.session": "s2" } })], "t9b");
  assert.equal(codex.lines.at(-1).cmd, "codex resume s2");
  assert.ok(plan("quit", [agent("t1q6", "idle")], [term("t1q6", LEAD)]).lines.every((l) => !l.cmd), "quitting keeps the terminal: nothing to resume");
});

test("kidStatus: done reads idle, error reads blocked, agents() first", () => {
  const listed = new Map([["t2", "working"]]);
  assert.deepEqual([
    kidStatus({ address: "t1", status: "done" }, listed),
    kidStatus({ address: "t1", status: "error" }, listed),
    kidStatus({ address: "t1", status: "idle" }, listed),
    kidStatus({ address: "t2", status: "done" }, listed),
  ], ["idle", "blocked", "idle", "working"]);
});

test("endPlan: nothing to end", () => {
  assert.equal(plan("close", [], [term("t1q6", { state: "finished" })]), null);
  assert.equal(plan("close", [], []), null);
});

test("endPlan: a terminal that isn't a known agent is named by its program", () => {
  const p = plan("close", [], [term("t7", { argv: ["/run/current-system/sw/bin/pi"], report: { app: "pi" }, name: "pi-run" })], "t7");
  assert.equal(p.app, "pi");
});

test("parseSubagents: an absent, empty or broken label is none", () => {
  assert.deepEqual(parseSubagents(undefined), []);
  assert.deepEqual(parseSubagents({ "agent.subagents": "" }), []);
  assert.deepEqual(parseSubagents({ "agent.subagents": "[{" }), []);
  assert.deepEqual(parseSubagents({ "agent.subagents": "{}" }), []);
  assert.deepEqual(parseSubagents({ "agent.subagents": '[{"description":"d","type":"Explore","status":"running","x":1}, null]' }),
    [{ description: "d", type: "Explore", status: "running" }]);
});

test("quitHint: what a person types or presses", () => {
  assert.deepEqual(["claude-code", "codex", "opencode", "zsh"].map(quitHint), ["/exit", "/quit", "ctrl+c", ""]);
});

test("endHeight: grows with lines and boxes, never below the failure states", () => {
  const base = { lines: [], kids: [], inner: [] };
  const least = endHeight(base);
  assert.equal(least, 36 + 42 + 104 + 14 + 14 + 32);
  const big = { lines: [{ text: "x".repeat(60) }, { text: "y" }, { text: "z" }], kids: [{}, {}], inner: [{}] };
  assert.equal(endHeight(big), 36 + 42 + (14 + 38 + 14 + 19 + 14 + 19) + (44 + 48) + (44 + 24) + 14 + 14 + 32);
});

test("endHeight: a long word wraps whole, so its line takes three rows", () => {
  // A 36-character word doesn't fit after the 26 before it and moves down
  // whole; the text after it takes the third row. Two rows cut off the buttons.
  const line = "It needs you: Bash: rm -rf 5c05c735-5a89-49a1-80d1-d4bfeede114d and the rest of the tree";
  const plan = { lines: [{ text: line, tone: "blocked" }], kids: [{}], inner: [] };
  assert.equal(endHeight(plan), 36 + 42 + (14 + 19 * 3) + (44 + 24) + 14 + 14 + 32);
});

test("endHeight: the resume command's box under its line", () => {
  const p = plan("close", [agent("t1q6", "idle")],
    [term("t1q6", { labels: { "agent.keep_warm": "1", "claude.session": "5c05c735-5a89-49a1-80d1-d4bfeede114d" } }), term("t1t1", { parent: "t1q6" })]);
  // Two one-row lines, the second with its box (gap 6 + 32), and the sub-agent box.
  assert.equal(endHeight(p), 36 + 42 + (14 + 19 + 14 + 19 + 6 + 32) + (44 + 24) + 14 + 14 + 32);
});
