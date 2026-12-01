import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import Tree from "../../mods/space-tree/main.js";

// The tree's rows: which are drawn for which spaces and agents, and what
// clicking, the header's chips and dragging ask herdr for.

const HOME = "/home/u";
const space = (id, folder, extra = {}) => ({ id, name: id, named: false, machine: null, active: false, status: null, folder: `${HOME}/${folder}`, tabs: [{ id: `tab-${id}` }], ...extra });
const git = (name, branch = "master", linked = false) => ({ name, branch, linked, repo: JSON.stringify([null, `${HOME}/${name}/.git`]) });
const agent = (address, spaceId, status = "idle", extra = {}) => ({ address, pane: `p-${address}`, space: spaceId, tab_name: "1", status, app: "codex", program: { name: "Codex" }, title: address, focused: false, ...extra });

// `world.spaces`: [space, its git or null]. Returns a started view.
async function start(world) {
  const store = { "machines.folded": JSON.stringify(world.folded ?? []), folded: JSON.stringify(world.closed ?? []) };
  globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
  mock({
    spaces: () => world.spaces.map(([s]) => s),
    panes: () => [],
    machines: () => [],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [] }) }),
    layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 268 } }] }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    shared: () => undefined,
    setShared: () => {},
    settings: () => ({}),
    window: () => ({ active: false }),
    run: () => {},
    props: () => ({}),
    agents: () => world.agents ?? [],
    terminals: () => world.terminals ?? [],
    focused: () => null,
    setAgentOrder: () => {},
    openOverlay: () => {},
  });
  const tasks = [];
  const cx = { timer: { every() {} }, spawn: (fn) => tasks.push(fn(cx)), notify() {}, stop_propagation() {} };
  const view = new Tree();
  view.init({}, cx);
  await Promise.all(tasks);
  for (const [s, g] of world.spaces) view.git[JSON.stringify([s.machine, s.folder])] = g;
  return { view, cx, store };
}

const drawn = (view, cx, id) => find(view.render(cx), id) !== null;
const ran = () => calls.filter(([name]) => name === "run").map(([, cmd, args]) => [cmd, args]);
// Presses and releases `id` without moving: a click on a row that can be dragged.
function press(view, cx, id) {
  find(view.render(cx), id).on.on_mouse_down_left({}, cx);
  calls.length = 0;
  find(view.render(cx), id).on.on_mouse_up_left({}, cx);
  return ran();
}
// Presses `from`, moves over `to`, releases there.
function drag(view, cx, from, to) {
  find(view.render(cx), from).on.on_mouse_down_left({}, cx);
  find(view.render(cx), to).on.on_mouse_move({}, cx);
  calls.length = 0;
  find(view.render(cx), to).on.on_mouse_up_left({}, cx);
  return ran();
}

const repoWorld = () => ({
  spaces: [
    [space("main", "nixos"), git("nixos")],
    [space("solar", "solar"), git("solar")],
    [space("wt1", "wt/a"), git("nixos", "feat/a", true)],
    [space("wt2", "wt/b"), git("nixos", "feat/b", true)],
    [space("games", "games"), null],
  ],
});

beforeEach(() => mock({}));

test("a repo with several spaces is a folder row over a row per space", async () => {
  const { view, cx } = await start(repoWorld());
  for (const id of ["folder-main", "space-main", "space-wt1", "space-wt2", "space-solar", "space-games"]) assert.equal(drawn(view, cx, id), true, id);
  assert.equal(drawn(view, cx, "folder-solar"), false);
});

test("clicking a space row shows it; clicking a folder row folds it", async () => {
  const { view, cx, store } = await start(repoWorld());
  assert.deepEqual(press(view, cx, "space-wt1"), [["space.select", { id: "wt1" }]]);
  assert.deepEqual(press(view, cx, "space-solar"), [["space.select", { id: "solar" }]]);
  assert.deepEqual(press(view, cx, "folder-main"), []);
  assert.equal(drawn(view, cx, "space-wt1"), false);
  assert.equal(drawn(view, cx, "folder-main"), true);
  assert.equal(JSON.parse(store.folded).length, 1);
});

test("right-click: space-menu on a space, the folder menu on a folder", async () => {
  const { view, cx } = await start(repoWorld());
  const menu = (id) => {
    calls.length = 0;
    find(view.render(cx), id).on.on_mouse_down_right({}, cx);
    return calls.find(([name]) => name === "openOverlay")[1];
  };
  assert.deepEqual(menu("space-wt1").props, { tab: "space", target: { id: "wt1" } });
  assert.equal(menu("space-wt1").mod, "space-menu");
  assert.equal(menu("space-solar").mod, "space-menu");
  assert.deepEqual(menu("folder-main"), { mod: "space-tree", kind: "popup", width: 200, height: 103,
    props: { folder: { space: "main", machine: null, root: `${HOME}/nixos` } } });
});

test("agents are drawn under their space, and hidden with a folded folder", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1"), agent("t2", "solar")] };
  const { view, cx } = await start(world);
  assert.equal(drawn(view, cx, "ag-t1"), true);
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }]]);
  press(view, cx, "folder-main");
  assert.equal(drawn(view, cx, "ag-t1"), false);
  assert.equal(drawn(view, cx, "ag-t2"), true);
});

test("the agents' order follows the tree, not agents()", async () => {
  const world = { ...repoWorld(), agents: [agent("t-solar", "solar"), agent("t-wt2", "wt2"), agent("t-main", "main")] };
  const { view, cx } = await start(world);
  calls.length = 0;
  view.render(cx);
  assert.deepEqual(calls.find(([name]) => name === "setAgentOrder")[1], ["t-main", "t-wt2", "t-solar"]);
});

test("header chips count who needs you and who is done, and show only above zero", async () => {
  const quiet = await start({ ...repoWorld(), agents: [agent("t1", "wt1", "working")] });
  assert.equal(drawn(quiet.view, quiet.cx, "chip-blocked"), false);
  assert.equal(drawn(quiet.view, quiet.cx, "chip-done"), false);
  const { view, cx } = await start({ ...repoWorld(), agents: [agent("t1", "wt1", "blocked"), agent("t2", "solar", "blocked"), agent("t3", "games", "done")] });
  assert.deepEqual(find(view.render(cx), "chip-blocked").kids, ["2 need you"]);
  assert.deepEqual(find(view.render(cx), "chip-done").kids, ["1 done"]);
});

test("a chip goes to the next such agent, after the focused one", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "blocked", { focused: true }), agent("t2", "solar", "blocked")] };
  const { view, cx } = await start(world);
  calls.length = 0;
  find(view.render(cx), "chip-blocked").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t2" }]]);
});

test("a chip opens the folded machine and folder its agent is in", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "done")], folded: [null] };
  const { view, cx } = await start(world);
  view.render(cx);
  view.closed.add(view.folders[0].key);
  assert.equal(drawn(view, cx, "ag-t1"), false);
  find(view.render(cx), "chip-done").on.on_click({}, cx);
  assert.equal(drawn(view, cx, "ag-t1"), true);
});

test("a sub-agent that needs you counts through its parent, and is drawn under it", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} }, { address: "t9", parent: "t1", state: "live", status: "blocked", labels: { "agent.ask": "Bash: ls" }, name: "explore" }] };
  const { view, cx } = await start(world);
  assert.deepEqual(find(view.render(cx), "chip-blocked").kids, ["1 needs you"]);
  assert.equal(drawn(view, cx, "sub-t9"), true);
});

test("a click on a sub-agent opens its own peek window over its terminal", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} }, { address: "t9", parent: "t1", state: "live", labels: {}, name: "explore" }] };
  const { view, cx } = await start(world);
  calls.length = 0;
  find(view.render(cx), "sub-t9").on.on_click({}, cx);
  const opened = calls.filter(([n]) => n === "openOverlay").map(([, spec]) => spec);
  assert.deepEqual(opened, [{
    kind: "window", key: "peek-t9", width: 820, height: 520,
    layout: { type: "column", children: [
      { type: "block", size: { px: 30 }, content: { mod: "agent-peek", props: { terminal: "t9" } } },
      { type: "block", content: { terminal: "t9" } },
    ] },
  }]);
  assert.deepEqual(ran(), [], "no pane.focus: it finds only the layout's own blocks");
});

test("a kept-warm sub-agent's row has the flame", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} },
      { address: "t9", parent: "t1", state: "live", labels: { "agent.keep_warm": "1" }, name: "warm" },
      { address: "t8", parent: "t1", state: "live", labels: {}, name: "cold" }] };
  const { view, cx } = await start(world);
  const flames = (id) => JSON.stringify(find(view.render(cx), id)).includes("flame.svg");
  assert.equal(flames("sub-t9"), true);
  assert.equal(flames("sub-t8"), false);
});

test("dragging a folder moves all its spaces, within the machine", async () => {
  const { view, cx } = await start(repoWorld());
  assert.deepEqual(drag(view, cx, "space-games", "folder-main"), [
    ["space.move", { id: "games", index: 1 }],
    ["space.move", { id: "wt1", index: 3 }],
    ["space.move", { id: "wt2", index: 4 }],
  ]);
});

test("dragging a worktree reorders it within its folder; the main checkout doesn't take a drop", async () => {
  const { view, cx } = await start(repoWorld());
  assert.deepEqual(drag(view, cx, "space-wt2", "space-wt1"), [
    ["space.move", { id: "wt2", index: 2 }],
    ["space.move", { id: "wt1", index: 3 }],
  ]);
  assert.deepEqual(drag(view, cx, "space-wt2", "space-main"), []);
  assert.deepEqual(drag(view, cx, "space-wt2", "space-solar"), []);
});

test("an agent shows its tab only when its space has several", async () => {
  const world = { spaces: [[space("one", "one"), null], [space("two", "two", { tabs: [{ id: "a" }, { id: "b" }] }), null]],
    agents: [agent("t1", "one", "idle", { tab_name: "1" }), agent("t2", "two", "idle", { tab_name: "2" })] };
  const { view, cx } = await start(world);
  const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
  assert.equal(texts(find(view.render(cx), "ag-t1")).includes("T1"), false);
  assert.equal(texts(find(view.render(cx), "ag-t2")).includes("T2"), true);
});
