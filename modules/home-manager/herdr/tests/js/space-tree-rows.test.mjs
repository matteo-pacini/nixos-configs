import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import Tree from "../../mods/space-tree/main.js";

// The tree's rows: which are drawn for which spaces and terminals, what each
// says about where it works, and what clicking, the header's chips and
// dragging ask herdr for.

const HOME = "/home/u";
const space = (id, folder, extra = {}) => ({ id, name: id, named: false, machine: null, active: false, status: null, folder: `${HOME}/${folder}`, tabs: [{ id: `tab-${id}` }], ...extra });
const git = (name, branch = "master", linked = false, top = `${HOME}/${name}`) => ({ name, branch, linked, top, oid: "abc1234def", ahead: 0, behind: 0, repo: JSON.stringify([null, `${HOME}/${name}/.git`]) });
const key = (folder) => JSON.stringify([null, folder]);
const agent = (address, spaceId, status = "idle", extra = {}) => ({ address, pane: `p-${address}`, space: spaceId, tab_name: "1", status, app: "codex", program: { name: "Codex" }, title: address, focused: false, ...extra });
// A shell pane in space `spaceId`, at its prompt unless `program` says otherwise.
const shell = (id, spaceId, cwd, extra = {}) => ({ pane: id, terminal: `t-${id}`, tab: `tab-${spaceId}`, cwd, app: null, program: { shell: true, name: "zsh", key: "shell" }, title: "zsh", name: null, status: null, focused: false, ...extra });

// `world.spaces`: [space, the git of its folder or null]; `world.panes`:
// panes(), by default one for each agent, in its space's folder; `world.git`:
// more places' git by folder. Returns a started view.
async function start(world) {
  const store = { "machines.folded": JSON.stringify(world.folded ?? []), folded: JSON.stringify(world.closed ?? []) };
  globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
  const folderOf = (id) => world.spaces.find(([s]) => s.id === id)?.[0].folder ?? null;
  const panes = world.panes ?? (world.agents ?? []).map((a) => ({ pane: a.pane, terminal: a.address, tab: `tab-${a.space}`, cwd: folderOf(a.space),
    app: a.app, program: { agent: true, name: a.program?.name }, title: a.title, name: null, status: a.status, focused: a.focused }));
  mock({
    spaces: () => world.spaces.map(([s]) => s),
    panes: () => panes,
    machines: () => [],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [] }) }),
    layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 340 } }] }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    shared: () => undefined,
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
  return { view, cx, store, tasks, panes };
}

const drawn = (view, cx, id) => find(view.render(cx), id) !== null;
const ran = () => calls.filter(([name]) => name === "run").map(([, cmd, args]) => [cmd, args]);
const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
const icons = (el) => (el?.kind === "svg" ? [el.arg] : (el?.kids ?? []).flatMap(icons));
const opened = () => calls.filter(([n]) => n === "openOverlay").map(([, spec]) => spec);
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
    [space("wt1", "wt/a"), git("nixos", "feat/a", true, `${HOME}/wt/a`)],
    [space("wt2", "wt/b"), git("nixos", "feat/b", true, `${HOME}/wt/b`)],
    [space("games", "games"), null],
  ],
});

beforeEach(() => mock({}));

test("each space is one row, in spaces' order; no folder or checkout rows", async () => {
  const { view, cx } = await start(repoWorld());
  for (const id of ["space-main", "space-solar", "space-wt1", "space-wt2", "space-games"]) assert.equal(drawn(view, cx, id), true, id);
  assert.equal(drawn(view, cx, "folder-main"), false);
  // Two spaces on one checkout are two rows, each with its own name.
  const two = await start({ spaces: [[space("herdr", "nixos"), git("nixos")], [space("release", "nixos"), git("nixos")]] });
  const tree = two.view.render(two.cx);
  assert.deepEqual([texts(find(tree, "space-herdr")), texts(find(tree, "space-release"))].map((t) => t.filter((s) => s.length > 1)), [["herdr"], ["release"]]);
});

test("a space's terminals hang under it in tab and pane order: agents and shells alike", async () => {
  const sp = space("work", "nixos", { tabs: [{ id: "tab-a" }, { id: "tab-b" }] });
  const world = { spaces: [[sp, git("nixos")]], agents: [agent("t1", "work")],
    panes: [shell("p2", "b", `${HOME}/nixos`), { pane: "p-t1", terminal: "t1", tab: "tab-a", cwd: `${HOME}/nixos`, app: "codex", program: { agent: true } }, shell("p3", "a", `${HOME}/nixos`)] };
  world.panes[0].tab = "tab-b";
  world.panes[2].tab = "tab-a";
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  const ids = [];
  (function walk(el) { if (el?.key && /^(ag|pane)-/.test(el.key)) ids.push(el.key); for (const k of el?.kids ?? []) if (typeof k === "object") walk(k); })(tree);
  assert.deepEqual(ids, ["ag-t1", "pane-p3", "pane-p2"]);
});

test("clicking a space row shows it; its chevron folds it, hiding its terminals", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1"), agent("t2", "solar")] };
  const { view, cx, store } = await start(world);
  assert.deepEqual(press(view, cx, "space-wt1"), [["space.select", { id: "wt1" }]]);
  assert.equal(drawn(view, cx, "ag-t1"), true);
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }]]);
  find(view.render(cx), "fold-wt1").on.on_mouse_down_left({}, cx);
  assert.equal(drawn(view, cx, "ag-t1"), false);
  assert.equal(drawn(view, cx, "ag-t2"), true);
  assert.deepEqual(JSON.parse(store.folded), ["sp-wt1"]);
});

test("right-click on a space opens space-menu for it", async () => {
  const { view, cx } = await start(repoWorld());
  calls.length = 0;
  find(view.render(cx), "space-wt1").on.on_mouse_down_right({}, cx);
  const [spec] = opened();
  assert.equal(spec.mod, "space-menu");
  assert.deepEqual(spec.props, { tab: "space", target: { id: "wt1" } });
});

test("the agents' order follows the tree, not agents()", async () => {
  const world = { ...repoWorld(), agents: [agent("t-solar", "solar"), agent("t-wt2", "wt2"), agent("t-main", "main")] };
  const { view, cx } = await start(world);
  calls.length = 0;
  view.render(cx);
  assert.deepEqual(calls.find(([name]) => name === "setAgentOrder")[1], ["t-main", "t-solar", "t-wt2"]);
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

test("a chip opens the folded machine and space its agent is in", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "done")], folded: [null], closed: ["sp-wt1"] };
  const { view, cx } = await start(world);
  assert.equal(drawn(view, cx, "ag-t1"), false);
  find(view.render(cx), "chip-done").on.on_click({}, cx);
  assert.equal(drawn(view, cx, "ag-t1"), true);
});

// --- What a row says ---

// Space "main" with three agents: in a subfolder of its repo, in another repo
// off master, and in a linked worktree.
const placesWorld = (extra = {}) => ({
  ...repoWorld(),
  panes: [
    { pane: "p-t1", terminal: "t1", tab: "tab-main", cwd: `${HOME}/nixos/sub`, app: "codex", program: { agent: true } },
    { pane: "p-t2", terminal: "t2", tab: "tab-main", cwd: `${HOME}/herdr`, app: "codex", program: { agent: true } },
    { pane: "p-t3", terminal: "t3", tab: "tab-main", cwd: `${HOME}/wt/peek`, app: "codex", program: { agent: true } },
  ],
  git: {
    [`${HOME}/nixos/sub`]: git("nixos"),
    [`${HOME}/herdr`]: git("herdr", "fix-x"),
    [`${HOME}/wt/peek`]: git("nixos", "feat/peek", true, `${HOME}/wt/peek`),
  },
  agents: [agent("t1", "main"), agent("t2", "main"), agent("t3", "main")],
  ...extra,
});

test("every row says where it works: the folder within its repo, then its checkout and branch", async () => {
  const { view, cx } = await start(placesWorld());
  const tree = view.render(cx);
  const t1 = texts(find(tree, "ag-t1"));
  assert.ok(t1.join("").includes("nixos/sub"), t1.join("|"));
  assert.deepEqual(texts(find(tree, "co-ag-t1")), ["master"]);
  assert.deepEqual(icons(find(tree, "co-ag-t1")), ["mods/space-tree/branch.svg"]);
  assert.deepEqual(texts(find(tree, "co-ag-t2")), ["fix-x"]);
  assert.deepEqual(texts(find(tree, "co-ag-t3")), ["feat/peek"]);
  assert.deepEqual(icons(find(tree, "co-ag-t3")), ["mods/space-tree/worktree.svg"]);
  // The checkout line names the repo in its tooltip.
  assert.match(find(tree, "co-ag-t2").tip, /^herdr · main checkout\n/);
});

test("outside git: the path from home, and no checkout line", async () => {
  const world = { spaces: [[space("games", "games"), null]], panes: [shell("p1", "games", "/mnt/games"), shell("p2", "games", `${HOME}/notes`)], git: { "/mnt/games": null, [`${HOME}/notes`]: null } };
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  assert.ok(texts(find(tree, "pane-p1")).join("").includes("/mnt/games"));
  assert.ok(texts(find(tree, "pane-p2")).join("").includes("~/notes"));
  assert.equal(find(tree, "co-pane-p1"), null);
});

test("a row has no checkout line while its place's git is unknown", async () => {
  const world = placesWorld();
  delete world.git[`${HOME}/herdr`];
  const { view, cx } = await start(world);
  assert.equal(find(view.render(cx), "co-ag-t2"), null);
});

test("a click on the checkout line copies the branch and doesn't focus the pane", async () => {
  const { view, cx } = await start({ ...placesWorld(), mock: { exec: async () => ({ code: 0, stdout: "", stderr: "" }), window: () => ({ active: false, platform: "linux" }) } });
  let stopped = false;
  calls.length = 0;
  find(view.render(cx), "co-ag-t2").on.on_click({}, { ...cx, stop_propagation: () => { stopped = true; } });
  assert.equal(stopped, true);
  assert.equal(ran().length, 0);
});

test("a branch's pull request is on the checkout line, with checks that run; passed checks say nothing", async () => {
  const { view, cx } = await start(placesWorld());
  const pk = JSON.stringify([git("herdr").repo, "fix-x"]);
  view.prs[pk] = { pr: { number: 284, state: "open", checks: { failed: [], running: ["build"], passed: 3 } }, next: Infinity };
  let line = find(view.render(cx), "co-ag-t2");
  assert.deepEqual(texts(line), ["fix-x", "#284", "CI"]);
  assert.deepEqual(icons(line), ["mods/space-tree/branch.svg", "mods/space-tree/pr.svg", "mods/space-tree/ci.svg"]);
  view.prs[pk].pr = { number: 284, state: "open", checks: { failed: [], running: [], passed: 3 } };
  assert.deepEqual(texts(find(view.render(cx), "co-ag-t2")), ["fix-x", "#284"]);
  view.prs[pk].pr = { number: 42, state: "merged", checks: { failed: [], running: [], passed: 0 } };
  line = find(view.render(cx), "co-ag-t2");
  assert.deepEqual(texts(line), ["fix-x", "#42 merged"]);
  assert.ok(icons(line).includes("mods/space-tree/merge.svg"));
});

test("only branches other than master and main are asked about, once until due", async () => {
  const { view, cx } = await start(placesWorld({ mock: { exec: async () => ({ code: 0, stdout: "git@github.com:me/x.git\n", stderr: "" }), window: () => ({ active: false }) } }));
  view.ps = view.ps ?? [];
  view.terms = new Map();
  const keys = new Set([key(`${HOME}/nixos/sub`), key(`${HOME}/herdr`), key(`${HOME}/wt/peek`)]);
  view.prAsking = true; // keep the asking loop from running
  view.wantPrs(Date.now(), keys, cx);
  assert.deepEqual([...view.prWanted].map((k) => JSON.parse(k)[1]).sort(), ["feat/peek", "fix-x"]);
  view.prWanted.clear();
  view.wantPrs(Date.now(), keys, cx);
  assert.equal(view.prWanted.size, 0, "not again while asked");
});

test("an agent that needs you says what it asks on its own line, the tool apart from the command", async () => {
  const world = placesWorld();
  world.agents[1] = agent("t2", "main", "blocked");
  world.terminals = [{ address: "t2", state: "live", labels: { "agent.ask": "Bash: git rebase" } }];
  const { view, cx } = await start(world);
  const row = texts(find(view.render(cx), "ag-t2"));
  assert.ok(row.includes("Bash") && row.includes("git rebase"), row.join("|"));
  // Where it works stays.
  assert.ok(find(view.render(cx), "co-ag-t2"));
});

test("a shell at its prompt is quiet; a running command shows in mono with its time; a full-screen program by name", async () => {
  const world = { spaces: [[space("s", "nixos"), git("nixos")]],
    panes: [shell("p1", "s", `${HOME}/nixos`),
      shell("p2", "s", `${HOME}/nixos`, { program: { shell: false, key: "nix", name: "nix" }, title: "nix build .#herdr-js" }),
      shell("p3", "s", `${HOME}/nixos`, { program: { shell: false, key: "nvim", name: "nvim" }, title: "nvim README.md", scroll: null })] };
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  assert.equal(texts(find(tree, "pane-p1"))[0], "zsh");
  assert.equal(icons(find(tree, "pane-p1")).includes("mods/space-tree/timer.svg"), false);
  assert.equal(texts(find(tree, "pane-p2"))[0], "nix build .#herdr-js");
  assert.ok(icons(find(tree, "pane-p2")).includes("mods/space-tree/timer.svg"));
  assert.equal(texts(find(tree, "pane-p3"))[0], "nvim");
  assert.equal(icons(find(tree, "pane-p3")).includes("mods/space-tree/timer.svg"), false);
});

test("a pane somebody named shows that name, whatever runs in it", async () => {
  const world = { spaces: [[space("s", "nixos"), git("nixos")]],
    panes: [shell("p1", "s", `${HOME}/nixos`, { name: "server", program: { shell: false, key: "bun", name: "bun" }, title: "bun dev" })] };
  const { view, cx } = await start(world);
  assert.equal(texts(find(view.render(cx), "pane-p1"))[0], "server");
});

test("a kept-warm agent says how long its cache has left on its folder line", async () => {
  const until = String(Math.floor(Date.now() / 1000) + 52 * 60 + 30);
  const world = { ...placesWorld(), terminals: [{ address: "t1", state: "live", labels: { "agent.keep_warm": "1", "agent.cache_until": until } }] };
  const { view, cx } = await start(world);
  const row = find(view.render(cx), "ag-t1");
  assert.ok(texts(row).includes("Cache 52m"));
  assert.ok(icons(row).includes("mods/space-tree/warm.svg"));
});

test("dragging a space reorders it within its machine", async () => {
  const { view, cx } = await start(repoWorld());
  assert.deepEqual(drag(view, cx, "space-wt2", "space-main"), [["space.move", { id: "wt2", index: 1 }]]);
  assert.deepEqual(drag(view, cx, "space-main", "space-wt1"), [["space.move", { id: "solar", index: 1 }], ["space.move", { id: "wt1", index: 2 }]]);
});

// --- Sub-agents ---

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
  assert.deepEqual(opened(), [{
    kind: "dialog", width: 820, height: 520,
    layout: { type: "column", children: [
      { type: "block", size: { px: 30 }, content: { mod: "agent-peek", props: { terminal: "t9" } } },
      { type: "block", content: { terminal: "t9" } },
    ] },
  }]);
  assert.deepEqual(ran(), [], "no pane.focus: it finds only the layout's own blocks");
});

test("a sub-agent working where its parent does has no address lines; one elsewhere has its own", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} },
      { address: "t8", parent: "t1", state: "live", cwd: `${HOME}/wt/a`, labels: {}, name: "here" },
      { address: "t9", parent: "t1", state: "live", cwd: `${HOME}/herdr`, labels: {}, name: "away" }],
    git: { [`${HOME}/herdr`]: git("herdr", "fix-x") } };
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  assert.equal(find(tree, "co-sub-t8"), null);
  assert.deepEqual(texts(find(tree, "co-sub-t9")), ["fix-x"]);
});

test("a kept-warm sub-agent's row has the warm mark", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")],
    terminals: [{ address: "t1", labels: {} },
      { address: "t9", parent: "t1", state: "live", cwd: `${HOME}/wt/a`, labels: { "agent.keep_warm": "1" }, name: "warm" },
      { address: "t8", parent: "t1", state: "live", cwd: `${HOME}/wt/a`, labels: {}, name: "cold" }] };
  const { view, cx } = await start(world);
  assert.ok(icons(find(view.render(cx), "sub-t9")).includes("mods/space-tree/warm.svg"));
  assert.equal(icons(find(view.render(cx), "sub-t8")).includes("mods/space-tree/warm.svg"), false);
});

test("a sub-agent kept as a pane is drawn once, under its parent", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working"), agent("t9", "wt1", "idle")],
    terminals: [{ address: "t1", state: "live", labels: {} }, { address: "t9", parent: "t1", state: "live", cwd: `${HOME}/wt/a`, labels: {}, name: "kept" }] };
  const { view, cx } = await start(world);
  calls.length = 0;
  const tree = view.render(cx);
  assert.equal(find(tree, "ag-t9"), null);
  assert.ok(find(tree, "sub-t9"));
  assert.deepEqual(calls.find(([name]) => name === "setAgentOrder")[1], ["t1"], "nor listed twice in the agents' order");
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

test("the rail shows a dot only on a space that is working, needs you or is done", async () => {
  const world = { spaces: ["working", "blocked", "done", "idle", null].map((s, i) => [space(`s${i}`, `f${i}`, { status: s }), null]),
    mock: { layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 44 } }] }) } };
  const { view, cx } = await start(world);
  const tree = view.render(cx);
  const dots = world.spaces.map(([s]) => find(tree, `space-${s.id}`).kids.length - 1);
  assert.deepEqual(dots, [1, 1, 1, 0, 0]);
});

test("the machine row: its drawing, name, OS, spaces and connection", async () => {
  const { view, cx } = await start(repoWorld());
  const row = find(view.render(cx), "machine-local");
  assert.ok(icons(row).includes("mods/space-tree/um890-pro.svg"));
  const words = texts(row);
  for (const w of ["BrightFalls", "NixOS", "5 spaces", "This computer"]) assert.ok(words.includes(w), `${w} in ${words.join("|")}`);
});

// --- Git, per place ---

test("git is looked at once for each place a terminal works", async () => {
  const world = placesWorld();
  world.panes.push(shell("p4", "main", `${HOME}/herdr`));
  const { view, panes } = await start(world);
  view.git = {};
  view.terms = new Map();
  const due = view.due(Date.now(), panes, view.places(panes));
  assert.deepEqual([...due].sort(), [`${HOME}/herdr`, `${HOME}/nixos/sub`, `${HOME}/wt/peek`].map(key).sort());
});

test("a pane's turn ending looks again at its place and the others in its repo", async () => {
  const world = placesWorld();
  world.panes.push(shell("p4", "main", `${HOME}/nixos`));
  world.git[`${HOME}/nixos`] = git("nixos");
  const { view, panes } = await start(world);
  view.terms = new Map();
  const busy = panes.map((p) => (p.pane === "p-t1" ? { ...p, status: "working" } : { ...p, program: { shell: true } }));
  view.due(Date.now(), busy, view.places(busy));
  const idle = panes.map((p) => ({ ...p, program: { shell: true } }));
  const due = view.due(Date.now(), idle, view.places(idle));
  assert.ok(due.has(key(`${HOME}/nixos/sub`)));
  assert.ok(due.has(key(`${HOME}/nixos`)), "the same repo's other place");
  assert.equal(due.has(key(`${HOME}/herdr`)), false);
});

// --- Quit and Close ---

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
