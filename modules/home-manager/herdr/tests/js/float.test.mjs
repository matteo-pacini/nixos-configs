import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import { FLOAT, floatOf, floatRuns, floatsOver, openFloat, ownRow } from "../../lib/float.js";
import FloatBar from "../../mods/float-bar/main.js";

const term = (address, extra = {}) => ({ address, state: "live", labels: {}, ...extra });
const float = (address, over, extra = {}) => term(address, { labels: { [FLOAT]: over }, program: { shell: true, name: "zsh" }, ...extra });
const hcCalls = () => calls.filter(([n]) => n === "hc").map(([, args]) => args);
const ok = { code: 0, stdout: "", stderr: "" };

test("a floating shell names its agent as its own machine does", () => {
  assert.equal(floatsOver(float("t7", "t1")), "t1");
  assert.equal(floatsOver(float("nexus/t7", "t1")), "nexus/t1");
  assert.equal(floatsOver(term("t7")), null);
  const terms = [float("t6", "t1", { state: "finished" }), float("nexus/t7", "t1"), float("t8", "t1")];
  assert.deepEqual([floatOf("t1", terms)?.address, floatOf("nexus/t1", terms)?.address, floatOf("t2", terms)], ["t8", "nexus/t7", null]);
});

test("floatRuns: the command in front, null at the prompt", () => {
  assert.equal(floatRuns(float("t7", "t1")), null);
  assert.equal(floatRuns(float("t7", "t1", { program: { shell: false, name: "node" }, title: "npm run dev" })), "npm run dev");
  assert.equal(floatRuns(float("t7", "t1", { program: { shell: false, name: "node" } })), "node");
  assert.equal(floatRuns(null), null);
});

test("openFloat makes one where the agent works, with no parent, and shows it once the app lists it", async () => {
  const terms = [term("nexus/t1", { labels: { "agent.dir": "/work/wt" } })];
  let waits = 0;
  mock({
    terminals: () => terms, panes: () => [{ terminal: "nexus/t1", app: "claude-code", cwd: "/start" }], openOverlay: () => {},
    hc: async () => ok,
    exec: async () => { if (++waits === 2) terms.push(float("nexus/t7", "t1")); return ok; },
  });
  await Promise.all([openFloat("nexus/t1"), openFloat("nexus/t1")]);
  assert.deepEqual(hcCalls(), [["run", "--bg", "--json", "--no-parent", "--no-notify", "--on", "nexus", "--cwd", "/work/wt", "--label", "workbench.float=t1"]], "a second press while it starts makes no second one");
  const opened = () => calls.filter(([n]) => n === "openOverlay").map(([, o]) => [o.kind, o.layout.children[0].content, o.layout.children[1].content]);
  const dialog = ["dialog", { mod: "float-bar", props: { terminal: "nexus/t7", agent: "nexus/t1" } }, { terminal: "nexus/t7" }];
  assert.deepEqual(opened(), [dialog]);
  calls.length = 0;
  await openFloat("nexus/t1");
  assert.deepEqual([hcCalls(), opened()], [[], [dialog]], "the same one again");
});

test("openFloat says why it couldn't", async () => {
  const notes = [];
  mock({ terminals: () => [term("t1", { cwd: "/w" })], panes: () => [], hc: async () => ({ code: 1, stdout: "", stderr: "no such folder\n" }), notify: (n) => notes.push(n) });
  await openFloat("t1");
  assert.deepEqual(notes, [{ title: "Couldn't open a floating shell", body: "no such folder", level: "error" }]);
});

test("ownRow takes the label off, gives it a tab and closes the dialog", async () => {
  mock({ hc: async () => ok, run: () => {}, closeOverlay: () => {} });
  await ownRow("t7", "ov");
  assert.deepEqual(calls, [["hc", ["label", "t7", "workbench.float="]], ["run", "terminal.keep", { terminal: "t7", place: "tab" }], ["closeOverlay", "ov"]]);
});

// The dialog's bar over t1's floating shell t7, with `tab` on screen.
function bar(extra = {}) {
  const w = { tab: "a" };
  mock({
    props: () => ({ terminal: "t7", agent: "t1", overlay: "ov" }),
    terminals: () => [term("t1", { name: "lead" }), float("t7", "t1", extra)],
    panes: () => [{ pane: "p1", terminal: "t1", tab: "a", app: "codex", name: "lead", focused: true, program: { agent: true } }, { pane: "p2", terminal: "t2", tab: "b", program: { shell: true } }],
    spaces: () => [{ id: "s", active: true, tabs: [{ id: "a", active: w.tab === "a" }, { id: "b", active: w.tab === "b" }] }],
    layout: () => ({ id: "root", children: [{ id: "stage", active: "main" }] }),
    agents: () => [], focused: () => null, settings: () => ({}), closeOverlay: () => {}, run: () => {}, hc: async () => ok,
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
  });
  const timers = [], tasks = [];
  const cx = { timer: { every: (_ms, fn) => timers.push(fn) }, notify() {}, spawn: (fn) => tasks.push(fn(cx)), stop_propagation() {} };
  const view = new FloatBar();
  view.init({}, cx);
  return { w, view, cx, tasks, tick: () => timers.forEach((fn) => fn(cx)) };
}
const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));

test("the bar says what runs and over which agent; Hide closes the dialog only", async () => {
  const { view, cx, tasks } = bar({ program: { shell: false, name: "node" }, title: "npm run dev" });
  assert.deepEqual(texts(view.render(cx)), ["t7", "npm run dev", "floating over lead", "Give it its own row", "Hide"]);
  calls.length = 0;
  find(view.render(cx), "hide").on.on_click({}, cx);
  assert.deepEqual(calls.filter(([n]) => ["closeOverlay", "run", "hc"].includes(n)), [["closeOverlay", "ov"]]);
  find(view.render(cx), "own-row").on.on_click({}, cx);
  await Promise.all(tasks);
  assert.ok(calls.some(([n, name]) => n === "run" && name === "terminal.keep"));
  assert.deepEqual(texts(bar().view.render(cx))[1], "zsh");
});

test("the dialog hides when another terminal comes on screen under it", () => {
  const { w, tick } = bar();
  tick();
  assert.equal(calls.some(([n]) => n === "closeOverlay"), false);
  w.tab = "b";
  tick();
  assert.ok(calls.some(([n, id]) => n === "closeOverlay" && id === "ov"));
});
