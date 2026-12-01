import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import Tree from "../../mods/space-tree/main.js";

// The tree's rows: which are drawn for which spaces and agents, and what
// clicking, the header's chips and dragging ask herdr for.

const HOME = "/home/u";
const space = (id, folder, extra = {}) => ({ id, name: id, named: false, machine: null, active: false, status: null, folder: `${HOME}/${folder}`, tabs: [{ id: `tab-${id}` }], ...extra });
const git = (name, branch = "master", linked = false, top = `${HOME}/${name}`) => ({ name, branch, linked, top, ahead: 0, behind: 0, repo: JSON.stringify([null, `${HOME}/${name}/.git`]) });
const key = (folder) => JSON.stringify([null, folder]);
const agent = (address, spaceId, status = "idle", extra = {}) => ({ address, pane: `p-${address}`, space: spaceId, tab_name: "1", status, app: "codex", program: { name: "Codex" }, title: address, focused: false, ...extra });

// `world.spaces`: [space, its git or null]; `world.panes`: panes(); `world.git`:
// more places' git by folder; `world.homes`: shared("space.homes"). Returns a
// started view.
async function start(world) {
  const store = { "machines.folded": JSON.stringify(world.folded ?? []), folded: JSON.stringify(world.closed ?? []) };
  globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
  mock({
    spaces: () => world.spaces.map(([s]) => s),
    panes: () => world.panes ?? [],
    machines: () => [],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [] }) }),
    layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 268 } }] }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    shared: (k) => (k === "space.homes" ? world.homes : undefined),
    setShared: () => {},
    settings: () => ({}),
    window: () => ({ active: false }),
    run: () => {},
    props: () => world.props ?? {},
    agents: () => world.agents ?? [],
    terminals: () => world.terminals ?? [],
    focused: () => null,
    setAgentOrder: () => {},
    openOverlay: () => {},
    closeOverlay: () => {},
    ...world.mock,
  });
  const tasks = [];
  const cx = { timer: { every() {} }, spawn: (fn) => tasks.push(fn(cx)), notify() {}, stop_propagation() {}, focus_handle: () => ({ focus() {} }) };
  const view = new Tree();
  view.init({}, cx);
  await Promise.all(tasks);
  // An overlay (world.props) has no git.
  if (view.git) {
    for (const [s, g] of world.spaces) view.git[JSON.stringify([s.machine, s.folder])] = g;
    for (const [folder, g] of Object.entries(world.git ?? {})) view.git[key(folder)] = g;
  }
  return { view, cx, store, tasks };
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
    props: { folder: { space: "main", machine: null, root: `${HOME}/nixos`, place: `${HOME}/nixos` } } });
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

test("a click on a sub-agent opens its own peek dialog over its terminal", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} }, { address: "t9", parent: "t1", state: "live", labels: {}, name: "explore" }] };
  const { view, cx } = await start(world);
  calls.length = 0;
  find(view.render(cx), "sub-t9").on.on_click({}, cx);
  const opened = calls.filter(([n]) => n === "openOverlay").map(([, spec]) => spec);
  assert.deepEqual(opened, [{
    kind: "dialog", width: 820, height: 520,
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
  const tree = view.render(cx);
  assert.equal(find(tree, "tab-t1"), null);
  // A tab icon and the number, not "T2", which reads like the address t2.
  const tab = find(tree, "tab-t2");
  assert.deepEqual(tab.kids.map((k) => k.arg ?? k.kids), ["mods/space-tree/tab.svg", ["2"]]);
});

// Space "main" (nixos at ~/nixos) with three agents: one in its own checkout,
// one in another repo, one in a worktree of nixos.
const placesWorld = (extra = {}) => ({
  ...repoWorld(),
  panes: [
    { pane: "p-t1", terminal: "t1", tab: "tab-main", cwd: `${HOME}/nixos/sub`, app: "codex" },
    { pane: "p-t2", terminal: "t2", tab: "tab-main", cwd: `${HOME}/herdr`, app: "codex" },
    { pane: "p-t3", terminal: "t3", tab: "tab-main", cwd: `${HOME}/wt/peek`, app: "codex" },
  ],
  git: {
    [`${HOME}/nixos/sub`]: git("nixos"),
    [`${HOME}/herdr`]: git("herdr", "fix-x"),
    [`${HOME}/wt/peek`]: git("nixos", "feat/peek", true, `${HOME}/wt/peek`),
  },
  agents: [agent("t1", "main"), agent("t2", "main"), agent("t3", "main")],
  ...extra,
});

test("an agent row shows its pane's branch label only when the pane works elsewhere than its space", async () => {
  const { view, cx } = await start(placesWorld());
  const tree = view.render(cx);
  assert.equal(find(tree, "bl-t1"), null);
  assert.ok(find(find(tree, "ag-t2"), "bl-t2"));
  assert.ok(find(find(tree, "ag-t3"), "bl-t3"));
});

test("the branch is the row's second line: the repo's name and branch for another repo, the branch for a worktree", async () => {
  const { view, cx } = await start(placesWorld());
  const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
  const tree = view.render(cx);
  const row = find(tree, "ag-t2");
  // The name keeps the first line to itself.
  assert.deepEqual(row.kids.map((k) => k.key), [null, "bl-t2"]);
  assert.deepEqual(texts(find(tree, "bl-t2")), ["herdr", "·", "fix-x"]);
  assert.deepEqual(texts(find(tree, "bl-t3")), ["feat/peek"]);
});

test("a click on the second line copies the branch and doesn't focus the pane", async () => {
  const { view, cx } = await start({ ...placesWorld(), mock: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), window: () => ({ active: false, platform: "linux" }) } });
  let stopped = false;
  calls.length = 0;
  find(view.render(cx), "bl-t2").on.on_click({}, { ...cx, stop_propagation: () => { stopped = true; } });
  assert.equal(stopped, true);
  assert.equal(ran().length, 0);
});

test("an agent that needs you shows what it asks on the second line, not its branch", async () => {
  const world = placesWorld();
  world.agents[1] = agent("t2", "main", "blocked");
  world.terminals = [{ address: "t2", state: "live", labels: { "agent.ask": "Bash: git rebase" } }];
  const { view, cx } = await start(world);
  const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
  const tree = view.render(cx);
  assert.equal(find(tree, "bl-t2"), null);
  assert.ok(texts(find(tree, "ag-t2")).includes("Bash: git rebase"));
  assert.equal(find(tree, "ag-t2").tip.split("\n")[1], "herdr · fix-x", "the branch is in the tooltip, under the name");
});

test("a right-clicked row has no tooltip until the pointer leaves it", async () => {
  const { view, cx } = await start(oneAgent());
  // An element with no tooltip set has no string `tip`.
  const tipped = () => typeof find(view.render(cx), "ag-t1").tip === "string";
  assert.equal(tipped(), true);
  find(view.render(cx), "ag-t1").on.on_mouse_down_right({}, cx);
  assert.equal(tipped(), false);
  find(view.render(cx), "ag-t1").on.on_hover(true, cx);
  assert.equal(tipped(), false, "still on the row");
  find(view.render(cx), "ag-t1").on.on_hover(false, cx);
  assert.equal(tipped(), true);
});

test("an agent row has no label while its pane's git is unknown", async () => {
  const world = placesWorld();
  delete world.git[`${HOME}/herdr`];
  const { view, cx } = await start(world);
  assert.equal(find(view.render(cx), "bl-t2"), null);
});

test("a checkout row counts the other checkouts its panes work in, each once, and lists them", async () => {
  const world = placesWorld();
  world.panes.push({ pane: "p-t4", terminal: "t4", tab: "tab-main", cwd: `${HOME}/herdr`, app: null });
  const { view, cx } = await start(world);
  const chip = find(view.render(cx), "also-main");
  assert.deepEqual(chip.kids, ["+2"]);
  assert.equal(chip.tip, "herdr · fix-x\nworktree · feat/peek");
  assert.equal(find(view.render(cx), "also-wt1"), null);
});

test("a single row has the +N chip too, and none when every pane is at home", async () => {
  const first = { pane: "p-s", terminal: "ts", tab: "tab-solar", cwd: `${HOME}/solar`, app: null };
  const world = { ...repoWorld(), panes: [first, { pane: "p-h", terminal: "th", tab: "tab-solar", cwd: `${HOME}/herdr`, app: null }],
    git: { [`${HOME}/herdr`]: git("herdr", "fix-x") } };
  const { view, cx } = await start(world);
  assert.deepEqual(find(view.render(cx), "also-solar").kids, ["+1"]);
  const home = await start({ ...repoWorld(), panes: [first, { ...first, pane: "p-2", cwd: `${HOME}/solar/src` }],
    git: { [`${HOME}/solar/src`]: git("solar") } });
  assert.equal(find(home.view.render(home.cx), "also-solar"), null);
});

test("a pin marks the pinned checkout's row, and a pinned single row, with the folder in its tooltip", async () => {
  const none = await start(repoWorld());
  assert.equal(find(none.view.render(none.cx), "pin-wt1"), null);
  const { view, cx } = await start({ ...repoWorld(), homes: { wt1: `${HOME}/wt/a`, solar: `${HOME}/solar` } });
  const tree = view.render(cx);
  assert.equal(find(find(tree, "space-wt1"), "pin-wt1").tip, `Home pinned: ${HOME}/wt/a`);
  assert.equal(find(find(tree, "space-wt2"), "pin-wt2"), null);
  assert.equal(find(find(tree, "folder-main"), "pin-main"), null);
  assert.equal(find(find(tree, "space-solar"), "pin-solar").tip, `Home pinned: ${HOME}/solar`);
});

test("a folded folder row shows the pin of a checkout inside it", async () => {
  const { view, cx } = await start({ ...repoWorld(), homes: { wt1: `${HOME}/wt/a` } });
  press(view, cx, "folder-main");
  assert.equal(find(find(view.render(cx), "folder-main"), "pin-main").tip, `Home pinned: ${HOME}/wt/a`);
});

test("the rail shows a dot only on a space that is working, needs you or is done", async () => {
  const world = { spaces: ["working", "blocked", "done", "idle", null].map((s, i) => [space(`s${i}`, `f${i}`, { status: s }), null]),
    mock: { layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 44 } }] }) } };
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  const dots = world.spaces.map(([s]) => find(tree, `space-${s.id}`).kids.length - 1);
  assert.deepEqual(dots, [1, 1, 1, 0, 0]);
});

test("a pinned space keeps its folder group whatever its first pane does", async () => {
  // wt1's first pane went to solar: by the live rule wt1 joins solar's folder.
  const moved = { ...repoWorld(), panes: [{ pane: "p-w", terminal: "tw", tab: "tab-wt1", cwd: `${HOME}/solar`, app: null }] };
  const live = await start(moved);
  assert.equal(drawn(live.view, live.cx, "folder-solar"), true);
  const pinned = await start({ ...moved, homes: { wt1: `${HOME}/wt/a` } });
  assert.equal(drawn(pinned.view, pinned.cx, "folder-solar"), false);
  assert.equal(drawn(pinned.view, pinned.cx, "space-wt1"), true);
});

test("a pinned home that git says is gone falls back to the live rule", async () => {
  const moved = { ...repoWorld(), panes: [{ pane: "p-w", terminal: "tw", tab: "tab-wt1", cwd: `${HOME}/solar`, app: null }],
    homes: { wt1: `${HOME}/gone` }, git: { [`${HOME}/gone`]: null } };
  const { view, cx } = await start(moved);
  assert.equal(drawn(view, cx, "folder-solar"), true);
});

test("pinned homes of closed spaces are dropped", async () => {
  const { view, cx } = await start({ ...repoWorld(), homes: { main: `${HOME}/nixos`, closed: "/x" } });
  calls.length = 0;
  view.render(cx);
  assert.deepEqual(calls.filter(([n, k]) => n === "setShared" && k === "space.homes").map(([, , v]) => v), [{ main: `${HOME}/nixos` }]);
});

test("git is looked at for each pane's place too, once per place", async () => {
  const world = placesWorld();
  world.panes.push({ pane: "p-t4", terminal: "t4", tab: "tab-main", cwd: `${HOME}/herdr`, app: null });
  const { view } = await start(world);
  view.git = {};
  const due = view.due(Date.now(), world.spaces.map(([s]) => s), world.panes);
  for (const f of [`${HOME}/nixos/sub`, `${HOME}/herdr`, `${HOME}/wt/peek`]) assert.ok(due.has(key(f)), f);
  // The four spaces besides main, and main's three pane places (its own is its first pane's).
  assert.equal(due.size, 7);
});

test("a pane's turn ending looks again at its own place and its space's", async () => {
  const world = placesWorld();
  const { view } = await start(world);
  const sp = world.spaces.map(([s]) => s);
  const busy = world.panes.map((p) => (p.pane === "p-t2" ? { ...p, status: "working" } : { ...p, program: { shell: true } }));
  view.due(Date.now(), sp, busy);
  const idle = world.panes.map((p) => ({ ...p, program: { shell: true } }));
  const due = view.due(Date.now(), sp, idle);
  assert.ok(due.has(key(`${HOME}/herdr`)));
  assert.ok(due.has(key(`${HOME}/nixos/sub`)));
  assert.equal(due.has(key(`${HOME}/solar`)), false);
});

// --- Quit and Close ---

const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
const opened = () => calls.filter(([n]) => n === "openOverlay").map(([, spec]) => spec);
// One agent, t1 in wt1, a Codex in a terminal of its own (`labels` on it).
const oneAgent = (status = "idle", labels = {}, extra = {}) => ({ ...repoWorld(), agents: [agent("t1", "wt1", status)],
  terminals: [{ address: "t1", name: "lead", state: "live", labels, report: { app: "codex" } }], ...extra });

test("the agent menu ends with a line, then Quit with the app's quit and Close", async () => {
  const { view, cx } = await start(oneAgent());
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_mouse_down_right({}, cx);
  const [spec] = opened();
  assert.equal(spec.height, 3 * 31 + 10 + 9, "Rename, Quit, Close and one line");
  const menu = await start({ ...oneAgent(), props: { ...spec.props, overlay: "ov" } });
  const tree = menu.view.render(menu.cx);
  assert.deepEqual(texts(find(tree, "tm-1")), ["Quit", "/quit"]);
  assert.deepEqual(texts(find(tree, "tm-2")), ["Close"]);
  assert.equal(find(tree, "tm-1").arg, undefined);
  assert.ok(JSON.stringify(tree).includes("mods/space-tree/log-out.svg"));
});

test("Quit is off, saying why, while the agent needs you", async () => {
  const { view, cx } = await start({ ...oneAgent("blocked"), props: { menu: "t1", app: "codex", blocked: true, overlay: "ov" } });
  const quit = find(view.render(cx), "tm-1");
  assert.deepEqual(texts(quit), ["Quit", "needs you"]);
  assert.equal(quit.on.on_click, undefined);
});

test("Quit on an idle agent opens the dialog already running; on a working one, asking first", async () => {
  for (const [status, start_] of [["idle", true], ["working", false]]) {
    const { view, cx } = await start({ ...oneAgent(status), props: { menu: "t1", app: "codex", overlay: "ov" } });
    calls.length = 0;
    find(view.render(cx), "tm-1").on.on_click({}, cx);
    assert.deepEqual(calls.map(([n]) => n).filter((n) => n.endsWith("Overlay")), ["closeOverlay", "openOverlay"], "the popup closes first");
    const [spec] = opened();
    assert.deepEqual({ ...spec, height: 0 }, { mod: "space-tree", kind: "dialog", width: 420, height: 0, props: { end: { verb: "quit", address: "t1", start: start_ } } }, status);
  }
});

test("a sub-agent row's right-click opens Quit and Close, 200 wide; a click still peeks", async () => {
  const world = { ...oneAgent("working"), terminals: [{ address: "t1", state: "live", labels: {} },
    { address: "t9", parent: "t1", state: "live", labels: {}, name: "explore", report: { app: "claude-code" } }] };
  const { view, cx } = await start(world);
  calls.length = 0;
  find(view.render(cx), "sub-t9").on.on_mouse_down_right({}, cx);
  const [spec] = opened();
  assert.deepEqual(spec, { mod: "space-tree", kind: "popup", width: 200, height: 2 * 31 + 10,
    props: { menu: "t9", sub: true, app: "claude-code", blocked: false } });
  const menu = await start({ ...world, props: { ...spec.props, overlay: "ov" } });
  const tree = menu.view.render(menu.cx);
  assert.deepEqual(texts(find(tree, "tm-0")), ["Quit", "/exit"]);
  assert.deepEqual(texts(find(tree, "tm-1")), ["Close"]);
  assert.equal(find(tree, "tm-2"), null);
});

test("a menu that starts with Quit opens with nothing selected; ↓ and ↑ start the selection", async () => {
  const world = { ...oneAgent("idle"), terminals: [{ address: "t1", state: "live", labels: {} },
    { address: "t9", parent: "t1", state: "live", labels: {}, name: "explore", report: { app: "claude-code" } }] };
  const keys = async (...pressed) => {
    const { view, cx } = await start({ ...world, props: { menu: "t9", sub: true, app: "claude-code", blocked: false, overlay: "ov" } });
    calls.length = 0;
    for (const key of pressed) find(view.render(cx), "tree-menu").on.on_key_down({ key }, cx);
    return opened().map((o) => o.props.end?.verb);
  };
  assert.deepEqual(await keys("enter"), [], "Enter alone ends nothing");
  assert.deepEqual(await keys("down", "enter"), ["quit"]);
  assert.deepEqual(await keys("up", "enter"), ["close"], "↑ from nothing is the last item");
  // The agent menu starts with Rename: selected as before.
  const { view, cx } = await start({ ...oneAgent(), props: { menu: "t1", app: "codex", overlay: "ov" } });
  calls.length = 0;
  find(view.render(cx), "tree-menu").on.on_key_down({ key: "enter" }, cx);
  assert.deepEqual(opened().map((o) => Object.keys(o.props)), [["rename", "value", "claude"]]);
});

test("Claude Code's own sub-agents show as a chip with their count, and in the tooltip", async () => {
  const inner = JSON.stringify([{ description: "Find space anchor code", type: "Explore", status: "running" }, { description: "Review", type: "general-purpose", status: "idle" }]);
  const { view, cx } = await start(oneAgent("working", { "agent.subagents": inner }));
  assert.deepEqual(texts(find(view.render(cx), "inner-t1")), ["2"]);
  assert.match(view.details("lead", { "agent.subagents": inner }, Date.now()), /\n2 sub-agents inside\n/);
  const quiet = await start(oneAgent("working", { "agent.subagents": "" }));
  assert.equal(find(quiet.view.render(quiet.cx), "inner-t1"), null);
});

test("a Claude Code session nobody named has its made-up title in the tooltip, under its name", async () => {
  const { view } = await start(oneAgent());
  const labels = { "claude.auto_title": "Webapp-login hc helper run", "agent.model": "Haiku 5.5" };
  assert.equal(view.details("webapp", labels, Date.now(), false, null, true),
    "webapp\nClaude Code's title: Webapp-login hc helper run\nHaiku 5.5\nRight-click for options");
  assert.equal(view.details("webapp", labels, Date.now(), false, null, false), "webapp\nHaiku 5.5\nRight-click for options");
  assert.equal(view.details("webapp", { "agent.model": "Haiku 5.5" }, Date.now(), false, null, true), "webapp\nHaiku 5.5\nRight-click for options");
});

// The dialog for `end`, with `exec` and `hc` handlers; its first job has run.
async function dialog(world, end, handlers = {}) {
  const d = await start({ ...world, props: { end, overlay: "ov" }, mock: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), ...handlers } });
  await Promise.all(d.tasks);
  return d;
}
const title = (view, cx) => texts(find(view.render(cx), "end-title"))[0];
const lines = (view, cx) => [0, 1, 2, 3].map((i) => find(view.render(cx), `end-line-${i}`)).filter(Boolean).map((l) => texts(l)[0]);

test("Close asks first for a working agent, then ends it and closes itself", async () => {
  const { view, cx, tasks } = await dialog(oneAgent("working"), { verb: "close", address: "t1", start: false });
  assert.equal(title(view, cx), "Close lead?");
  assert.deepEqual(lines(view, cx), ["It is working. Closing stops it mid-turn.", "Its pane closes."]);
  calls.length = 0;
  find(view.render(cx), "end-go").on.on_click({}, cx);
  assert.equal(find(view.render(cx), "end-go"), null, "running: no primary");
  assert.equal(find(view.render(cx), "end-cancel").on.on_click, undefined, "running: can't cancel");
  assert.deepEqual(lines(view, cx), ["Ending lead…"]);
  await Promise.all(tasks);
  assert.deepEqual(calls.filter(([n]) => n === "exec" || n === "closeOverlay").map(([n, a, b]) => (n === "exec" ? [n, a, b.slice(2)] : [n, a])),
    [["exec", "sh", ["close", "1", "0", "t1"]], ["closeOverlay", "ov"]]);
});

test("the resume command shows whole in its own box, and a click copies it", async () => {
  const { view, cx } = await dialog(oneAgent("working", { "codex.session": "019a2c4e-77b1-7f02-9c3d-5e8f1a2b3c4d" }), { verb: "close", address: "t1", start: false });
  assert.deepEqual(lines(view, cx), ["It is working. Closing stops it mid-turn.", "Its pane closes. This still opens the session:"]);
  const box = find(view.render(cx), "end-cmd-1");
  assert.deepEqual(texts(box), ["codex resume 019a2c4e-77b1-7f02-9c3d-5e8f1a2b3c4d"]);
  assert.match(box.tip, /copy codex resume 019a2c4e/);
  calls.length = 0;
  box.on.on_click({}, cx);
  assert.deepEqual(calls.filter(([n]) => n === "exec").map(([, , args]) => args.at(-1)), ["codex resume 019a2c4e-77b1-7f02-9c3d-5e8f1a2b3c4d"]);
});

test("a dialog opened to start runs at once", async () => {
  const { tasks } = await dialog(oneAgent(), { verb: "close", address: "t1", start: true });
  await Promise.all(tasks);
  assert.deepEqual(calls.filter(([n]) => n === "exec" || n === "closeOverlay").map(([n]) => n), ["exec", "closeOverlay"]);
});

test("a close that failed says why and that nothing changed", async () => {
  const { view, cx, tasks } = await dialog(oneAgent(), { verb: "close", address: "t1", start: true },
    { exec: async () => ({ code: 1, stdout: "", stderr: "nexus is not connected" }) });
  await Promise.all(tasks);
  assert.equal(title(view, cx), "Couldn’t close lead");
  assert.deepEqual(lines(view, cx), ["hc kill failed: nexus is not connected", "Nothing changed."]);
  assert.deepEqual(texts(find(view.render(cx), "end-cancel")), ["Close"]);
  assert.equal(calls.some(([n]) => n === "closeOverlay"), false);
});

test("an agent that ended before the dialog opened: nothing to do", async () => {
  const world = { ...oneAgent(), terminals: [{ address: "t1", state: "finished", labels: {} }] };
  const { view, cx } = await dialog(world, { verb: "quit", address: "t1", start: false });
  assert.equal(title(view, cx), "t1 has ended");
  assert.deepEqual(lines(view, cx), ["It ended while this was open. Nothing to do."]);
  assert.equal(find(view.render(cx), "end-go"), null);
});

test("a quit that didn't take offers Close, which closes it", async () => {
  // A Codex still in front of its shell however long it waits.
  const live = { state: "live", pid: 1, argv: ["zsh"], foreground: { pid: 2, argv: ["codex"] }, status: { state: "idle" } };
  const hc = async (args) => (args[0] === "get" ? { code: 0, stdout: JSON.stringify(live) } : { code: 0, stdout: "", stderr: "" });
  const { view, cx, tasks } = await dialog(oneAgent(), { verb: "quit", address: "t1", start: true }, { hc });
  await Promise.all(tasks);
  assert.equal(title(view, cx), "lead didn’t quit", view.error);
  assert.deepEqual(lines(view, cx), ["It was still running after 30 s.", "Close ends its terminal instead."]);
  calls.length = 0;
  find(view.render(cx), "end-go").on.on_click({}, cx);
  await Promise.all(tasks);
  assert.deepEqual(calls.filter(([n]) => n === "exec" || n === "closeOverlay").map(([n, a, b]) => (n === "exec" ? [n, a, b.slice(2)] : [n, a])),
    [["exec", "sh", ["close", "1", "0", "t1"]], ["closeOverlay", "ov"]]);
});

test("the dialog lists the sub-agents that end with it, in a box", async () => {
  const world = { ...oneAgent("idle", { "agent.subagents": JSON.stringify([{ description: "Read hooks reference", type: "general-purpose", status: "running" }]) }),
    terminals: [{ address: "t1", name: "lead", state: "live", report: { app: "codex" },
      labels: { "agent.subagents": JSON.stringify([{ description: "Read hooks reference", type: "general-purpose", status: "running" }]) } },
    { address: "t9", parent: "t1", state: "live", status: "working", labels: {}, name: "close-docs" }] };
  const { view, cx } = await dialog(world, { verb: "close", address: "t1", start: false });
  const tree = view.render(cx);
  assert.deepEqual(texts(find(tree, "end-kids")), ["This sub-agent ends with it:", "close-docs"]);
  assert.deepEqual(texts(find(tree, "end-inner")), ["Its own sub-agent inside Claude Code stops too:", "Read hooks reference", "general-purpose"]);
});
