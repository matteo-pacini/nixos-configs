import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import AgentPeek from "../../mods/agent-peek/main.js";
import { forget } from "../../mods/agent-peek/lib/placegit.js";

// The sub-agent peek dialog's bar: its switch and buttons, and what they ask
// herdr for.

const NOW_S = Math.floor(Date.now() / 1000);
const kid = (labels = {}, extra = {}) => ({ address: "t9", parent: "t1", report: { app: "claude-code" }, state: "live", name: "explore",
  labels: { "agent.cache_ttl": "1h", "agent.cache_until": String(NOW_S + 40 * 60), ...labels }, ...extra });

function start({ term = kid(), terms = [], panes = [], exec } = {}) {
  mock({
    agents: () => [],
    terminals: () => [{ address: "t1", name: "lead", state: "live", labels: {} }, term, ...terms],
    panes: () => panes,
    spaces: () => [{ id: "s1", machine: null, folder: "/r/app", tabs: [{ id: "tab1" }] }],
    shared: () => undefined,
    window: () => ({ active: false }),
    settings: () => ({}),
    exec,
    props: () => ({ terminal: "t9", overlay: "o1" }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    run: () => {},
    closeOverlay: () => null,
    hc: async () => ({ code: 0, stdout: "", stderr: "" }),
  });
  const timers = {}, tasks = [];
  const cx = { timer: { every: (ms, fn) => { timers[ms] = fn; } }, spawn: (fn) => tasks.push(fn(cx)), notify() {}, stop_propagation() { cx.stopped = true; } };
  const view = new AgentPeek();
  view.init({}, cx);
  const tick = async () => {
    timers[1000](cx);
    await Promise.all(tasks.splice(0));
  };
  return { view, cx, timers, tick };
}
const text = (el) => (el.kids ?? []).filter((c) => typeof c === "string").join("");
const icons = (el) => (el?.kind === "svg" ? [el.arg] : (el?.kids ?? []).flatMap(icons));
const asked = () => calls.filter(([n]) => n === "run" || n === "closeOverlay" || n === "hc").map(([n, ...a]) => [n, ...a]);

test("a Claude Code sub-agent's bar has the switch, '+N' and all", () => {
  const { view, cx } = start({ term: kid({ "agent.keep_warm": "1" }),
    terms: [{ address: "t10", parent: "t9", report: { app: "claude-code" }, state: "live", labels: { "agent.keep_warm": "1" } }] });
  const sw = find(view.render(cx), "peek-warm");
  assert.ok(sw);
  assert.match(text(sw), /^Warm · \d+m · \+1$/);
});

test("no switch on a sub-agent that isn't Claude Code", () => {
  const { view, cx } = start({ term: { address: "t9", parent: "t1", report: { app: "opencode" }, state: "live", labels: { "agent.cache_ttl": "1h" } } });
  assert.equal(find(view.render(cx), "peek-warm"), null);
});

test("the switch toggles the branch", async () => {
  const { view, cx } = start();
  const sw = find(view.render(cx), "peek-warm");
  calls.length = 0;
  sw.on.on_click({}, cx);
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(asked(), [["hc", ["label", "t9", "agent.keep_warm=1"]]]);
});

test("Go to pane closes the dialog before it focuses the agent's pane", () => {
  const { view, cx } = start({ panes: [{ pane: "p7", terminal: "t9" }] });
  const b = find(view.render(cx), "keep");
  assert.equal(text(b), "Go to pane");
  calls.length = 0;
  b.on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"], ["run", "pane.focus", { pane: "p7" }]]);
});

test("Open in tab gives a pane-less agent a tab; ✕ closes", () => {
  const { view, cx } = start();
  calls.length = 0;
  const b = find(view.render(cx), "keep");
  assert.equal(text(b), "Open in tab");
  b.on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"], ["run", "terminal.keep", { terminal: "t9" }]]);
  calls.length = 0;
  find(view.render(cx), "close").on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"]]);
});

test("the state reads as the tree's: done is idle, error needs you", () => {
  const state = (status) => {
    const { view, cx } = start({ term: kid({}, { status }) });
    const tree = view.render(cx);
    const icon = icons(find(tree, "peek-state"))[0] ?? null;
    return [text(find(tree, "peek-word")), icon];
  };
  // Idle is a hollow ring, drawn without an icon.
  assert.deepEqual(state("done"), ["idle", null]);
  assert.deepEqual(state("error"), ["needs you", "mods/space-tree/ask.svg"]);
  assert.deepEqual(state("working"), ["working", "mods/space-tree/working.svg"]);
});

test("the bar redraws every 30 s for the countdown", () => {
  assert.ok(30000 in start().timers);
});

// Checkouts git knows, by folder: [common dir, branch].
const GIT = { "/r/app": ["/r/app/.git", "master"], "/r/app-peek": ["/r/app/.git", "feat/peek"] };
async function git(_cmd, args, { cwd }) {
  const [common, branch] = GIT[cwd] ?? [];
  const ok = (stdout) => ({ code: 0, stdout, stderr: "" });
  if (!common) return { code: 128, stdout: "", stderr: "fatal: not a git repository" };
  if (args.includes("status")) return ok(`# branch.oid 1234567890\n# branch.head ${branch}\n`);
  if (args.includes("--show-toplevel")) return ok(`${cwd}\n`);
  if (args.includes("--git-common-dir")) return ok(`${common}\n`);
  return { code: 1, stdout: "", stderr: "" };
}
const allText = (el) => (typeof el === "string" ? el : (el?.kids ?? []).map(allText).join(""));

test("a pane-less sub-agent in a linked worktree: the compare icon, whatever its parent's pane", async () => {
  forget();
  const { view, cx, tick } = start({ term: kid({}, { cwd: "/r/app-peek" }), exec: git,
    panes: [{ pane: "p1", terminal: "t1", tab: "tab1", cwd: "/r/app" }] });
  await tick();
  const label = find(view.render(cx), "peek-branch");
  assert.equal(allText(label), "feat/peek");
  assert.deepEqual(icons(label), ["mods/workspace-chrome/git-compare.svg"]);
});

test("a pane-less sub-agent in a main checkout: the branch icon", async () => {
  forget();
  const { view, cx, tick } = start({ term: kid({}, { cwd: "/r/app" }), exec: git });
  await tick();
  const label = find(view.render(cx), "peek-branch");
  assert.equal(allText(label), "master");
  assert.deepEqual(icons(label), ["mods/workspace-chrome/git-branch.svg"]);
});

test("no label outside a repo", async () => {
  forget();
  const { view, cx, tick } = start({ term: kid({}, { cwd: "/tmp" }), exec: git });
  await tick();
  assert.equal(find(view.render(cx), "peek-branch"), null);
});
