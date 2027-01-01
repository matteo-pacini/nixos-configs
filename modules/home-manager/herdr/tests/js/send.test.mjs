import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import { JOB, subtree, sendPlan, closingNote, send } from "../../lib/send.js";
import PaneMenu from "../../mods/pane-menu/main.js";
import Tree from "../../mods/space-tree/main.js";

// Send to space: what it offers for a terminal, what a click moves, and how
// the move runs against herdr, which parks and keeps in the background.

const space = (id, tabs, extra = {}) => ({ id, name: id, machine: null, active: false, tabs: tabs.map((t) => ({ id: t })), ...extra });
const pane = (terminal, tab, extra = {}) => ({ pane: `p-${terminal}`, terminal, tab, name: null, ...extra });

// An agent t1 in tab a1 of space "alpha" with: a sub-agent t2 kept beside it
// in a1, a command t3 it started kept in its own tab a2, the command's own
// child t4 with no pane, and t5, a sub-agent of t2, kept in space "notes".
// alpha also holds a shell t9 that is nobody's.
const world = () => ({
  terms: [{ address: "t1", name: "lead" }, { address: "t2", parent: "t1" }, { address: "t3", parent: "t1" },
    { address: "t4", parent: "t3" }, { address: "t5", parent: "t2" }, { address: "t9" }],
  panes: [pane("t1", "a1"), pane("t2", "a1", { name: "helper" }), pane("t3", "a2"), pane("t9", "a3"), pane("t5", "n1")],
  spaces: [space("alpha", ["a1", "a2", "a3"]), space("notes", ["n1"]), space("far", ["f1"], { machine: "nexus" }), space("scratch", ["s1"])],
});

test("a terminal's subtree is itself, then each terminal under it, parents before their children", () => {
  assert.deepEqual(subtree("t1", world().terms), ["t1", "t2", "t3", "t5", "t4"]);
  assert.deepEqual(subtree("t9", world().terms), ["t9"]);
});

test("an agent takes every kept terminal under it, wherever it is, to this computer's other spaces", () => {
  const plan = sendPlan("t1", world());
  assert.equal(plan.from.id, "alpha");
  assert.deepEqual(plan.targets.map((s) => s.id), ["notes", "scratch"]);
  assert.deepEqual(plan.moving.map((m) => [m.terminal, m.tab, m.name]),
    [["t1", "a1", null], ["t2", "a1", "helper"], ["t3", "a2", null], ["t5", "n1", null]]);
});

test("a terminal under another goes only with it, and saying so; remote ones and a lone space can't go", () => {
  const w = world();
  assert.deepEqual(sendPlan("t2", w), { reason: "goes with lead" });
  assert.deepEqual(sendPlan("t5", w), { reason: "goes with t2" });
  w.terms.find((t) => t.address === "t1").name = "a-rather-long-agent-name";
  assert.deepEqual(sendPlan("t2", w), { reason: "goes with a-rather-long…" });
  assert.deepEqual(sendPlan("nexus/t7", w), { reason: "this computer only" });
  assert.deepEqual(sendPlan("t9", { ...w, spaces: [space("alpha", ["a1", "a2", "a3"])] }), { reason: "no other space" });
  // A parent that is gone leaves its child free to go.
  assert.equal(sendPlan("t2", { ...w, terms: w.terms.filter((t) => t.address !== "t1") }).reason, undefined);
});

test("the popup's note names the spaces the move empties, which herdr then closes", () => {
  const w = world();
  assert.equal(closingNote(sendPlan("t1", w).moving, w.panes, w.spaces), "notes closes: this is its last terminal.");
  const lone = { ...w, panes: w.panes.filter((p) => p.terminal !== "t9") };
  assert.equal(closingNote(sendPlan("t1", lone).moving, lone.panes, lone.spaces), "alpha and notes close: their last terminals go.");
  const two = { ...lone, panes: lone.panes.filter((p) => p.terminal !== "t5") };
  assert.equal(closingNote(sendPlan("t1", two).moving, two.panes, two.spaces), "alpha closes: these are its last terminals.");
  assert.equal(closingNote(sendPlan("t9", { ...w, panes: [...w.panes, pane("t8", "a3")] }).moving, [...w.panes, pane("t8", "a3")], w.spaces), null);
});

// herdr as the move sees it: park takes a pane away, and the labels
// herdr.space and herdr.tab give the terminal a pane in a new tab of that
// space (`refuse`: terminals it gives none anywhere but alpha), each a moment
// later, as herdr does in the background. `shown` is the tab on screen.
function herdr(w, refuse = []) {
  const state = { panes: w.panes.map((p) => ({ ...p })), shown: w.panes.find((p) => p.terminal === "t9").tab, tick: [], tabs: {} };
  const spaces = () => w.spaces.map((s) => {
    const tabs = [...s.tabs, ...(state.tabs[s.id] ?? []).map((id) => ({ id }))].map((c) => ({ ...c, active: c.id === state.shown }));
    return { ...s, tabs, active: tabs.some((c) => c.active) };
  });
  const handlers = {
    panes: () => state.panes, spaces, terminals: () => w.terms.map((t) => ({ state: "live", ...t })), focused: () => null,
    layout: () => ({ id: "root", children: [{ id: "stage", active: "main" }] }),
    run: (name, args) => {
      if (name === "terminal.park") state.tick.push(() => (state.panes = state.panes.filter((p) => p.terminal !== args.terminal)));
      if (name === "pane.focus") state.shown = state.panes.find((p) => p.pane === args.pane).tab;
    },
    hc: async ([verb, terminal, at, tab]) => {
      assert.equal(verb, "label");
      const space = at.replace("herdr.space=", ""), id = tab.replace("herdr.tab=", "");
      if (space === "alpha" || !refuse.includes(terminal)) state.tick.push(() => {
        (state.tabs[space] ??= []).push(id);
        state.panes.push(pane(terminal, id, { pane: `new-${terminal}` }));
      });
      return { code: 0, stdout: "", stderr: "" };
    },
  };
  mock(handlers);
  const wait = async () => state.tick.splice(0).forEach((f) => f());
  return { state, wait, handlers, spaceOf: (t) => spaces().find((s) => s.tabs.some((c) => c.id === state.panes.find((p) => p.terminal === t)?.tab))?.id };
}

const ran = () => calls.filter(([n]) => n === "run").map(([, name, args]) => [name, args]);

test("a move parks every pane and gives each a tab of its own in the space, names them again, and leaves the screen alone", async () => {
  const w = world();
  const { state, wait, spaceOf } = herdr(w);
  const was = state.shown;
  const lost = await send(sendPlan("t1", w), w.spaces[3], wait);
  assert.deepEqual(lost, []);
  assert.deepEqual(ran(), [
    ["terminal.park", { terminal: "t1" }], ["terminal.park", { terminal: "t2" }], ["terminal.park", { terminal: "t3" }], ["terminal.park", { terminal: "t5" }],
    ["pane.rename", { pane: "new-t2", name: "helper" }],
  ]);
  assert.equal(state.shown, was);
  assert.deepEqual(["t1", "t2", "t3", "t5"].map(spaceOf), ["scratch", "scratch", "scratch", "scratch"]);
  assert.equal(new Set(state.panes.map((p) => p.tab)).size, state.panes.length, "no two share a tab");
});

test("a terminal that was on screen is on screen in its new space", async () => {
  const w = world();
  const { state, wait } = herdr(w);
  state.shown = w.panes.find((p) => p.terminal === "t1").tab;
  await send(sendPlan("t1", { ...w, panes: w.panes.filter((p) => p.terminal !== "t2") }), w.spaces[3], wait);
  assert.deepEqual(ran().at(-1), ["pane.focus", { pane: "new-t1" }]);
});

test("a terminal herdr gives no pane goes back to its old space, and is named among the lost", async () => {
  const w = world();
  const { wait, spaceOf } = herdr(w, ["t3"]);
  const lost = await send(sendPlan("t1", w), w.spaces[3], wait);
  assert.deepEqual(lost, ["t3"]);
  assert.deepEqual([spaceOf("t3"), spaceOf("t1")], ["alpha", "scratch"]);
});

// pane-menu for a right-click on `terminal`'s pane, or its popup of spaces
// (`send`), in the world above.
async function menu(w, props) {
  const store = {};
  mock({
    terminals: () => w.terms.map((t) => ({ state: "live", labels: {}, ...t })),
    panes: () => w.panes.map((p) => ({ cwd: "/home/u", app: null, program: { shell: true }, status: null, ...p })),
    spaces: () => w.spaces,
    exec: async () => ({ code: 0, stdout: "git=none\n", stderr: "" }),
    keys: () => [],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ overlay: "ov", ...props }),
    shared: (k) => store[k],
    setShared: (k, v) => (store[k] = v),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new PaneMenu();
  view.init({}, cx);
  await Promise.all(tasks);
  return { view, store };
}

const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));

test("the pane menu's Send to space opens the popup of spaces for that terminal, as tall as it needs", async () => {
  const { view } = await menu(world(), { tab: "pane", target: { pane: "p-t9", terminal: "t9" } });
  const list = view.items();
  const at = list.findIndex((it) => it.label === "Send to space");
  const item = list[at];
  assert.equal(list[at - 1].label, "Rename");
  assert.equal(item.hint, "▸");
  calls.length = 0;
  item.act();
  const [, spec] = calls.find(([n]) => n === "openOverlay");
  assert.deepEqual(spec, { mod: "pane-menu", kind: "popup", width: 220, height: 2 * 31 + 10, props: { send: { terminal: "t9" } } });
});

test("for a sub-agent's or a command's pane it is off, naming what it goes with", async () => {
  const { view } = await menu(world(), { tab: "pane", target: { pane: "p-t2", terminal: "t2" } });
  const item = view.items().find((it) => it.label === "Send to space");
  assert.equal(item.disabled, true);
  assert.equal(item.hint, "goes with lead");
});

test("the popup lists the other spaces with their pane counts and says what closes; a click leaves the move for the sidebar", async () => {
  const { view, store } = await menu(world(), { send: { terminal: "t1" } });
  const tree = view.render({});
  assert.deepEqual(texts(find(tree, "pm-0")), ["N", "notes", "1"]);
  assert.deepEqual(texts(find(tree, "pm-1")), ["S", "scratch", "0"]);
  assert.ok(texts(tree).includes("notes closes: this is its last terminal."));
  calls.length = 0;
  view.choose(1);
  assert.deepEqual(store[JOB], { terminal: "t1", target: "scratch" });
  assert.deepEqual(ran(), []);
});

test("the sidebar takes a move once, runs one at a time, and says when a terminal couldn't go", async () => {
  const w = world();
  const store = { [JOB]: { terminal: "t1", target: "scratch" } };
  const { state, wait, handlers, spaceOf } = herdr(w, ["t3"]);
  const notes = [];
  mock({ ...handlers, shared: (k) => store[k], setShared: (k, v) => (store[k] = v), notify: (n) => notes.push(n) });
  const tree = Object.create(Tree.prototype);
  const tasks = [];
  const cx = { spawn: (fn) => tasks.push(fn(cx)), sleep: wait, notify() {} };
  tree.takeJob(cx);
  assert.equal(store[JOB], null, "taken, so it runs once");
  // Another move, asked for while the first runs, waits its turn.
  store[JOB] = { terminal: "t9", target: "notes" };
  tree.takeJob(cx);
  assert.equal(tasks.length, 1, "one move at a time");
  await Promise.all(tasks);
  assert.equal(spaceOf("t3"), "alpha");
  assert.deepEqual(state.panes.map((p) => p.terminal).sort(), ["t1", "t2", "t3", "t5", "t9"]);
  assert.deepEqual(notes, [{ title: "Couldn't send lead to scratch", body: "herdr gave t3 no pane there; kept back in alpha.", level: "error" }]);
  tree.takeJob(cx);
  assert.equal(tasks.length, 2, "then the next one runs");
});
