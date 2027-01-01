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
// more places' git by folder; `world.shut`: the terminals whose children
// are folded; `world.on`: the terminal whose pane is on screen. Returns a
// started view.
async function start(world) {
  const store = { "machines.folded": JSON.stringify(world.folded ?? []), folded: JSON.stringify(world.closed ?? []),
    ...(world.shut ? { "agents.folded": JSON.stringify(world.shut) } : {}) };
  globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
  const folderOf = (id) => world.spaces.find(([s]) => s.id === id)?.[0].folder ?? null;
  const panes = world.panes ?? (world.agents ?? []).map((a) => ({ pane: a.pane, terminal: a.address, tab: `tab-${a.space}`, cwd: folderOf(a.space),
    app: a.app, program: { agent: true, name: a.program?.name }, title: a.title, name: null, status: a.status, focused: a.focused }));
  mock({
    spaces: () => world.spaces.map(([s]) => {
      const tab = panes.find((p) => p.terminal === world.on)?.tab;
      return tab ? { ...s, active: s.tabs.some((c) => c.id === tab), tabs: s.tabs.map((c) => ({ ...c, active: c.id === tab })) } : s;
    }),
    panes: () => (world.on ? panes.map((p) => ({ ...p, focused: p.terminal === world.on })) : panes),
    keys: () => [{ section: "global", action: "status-bar.float", keys: "ctrl-`" }],
    machines: () => [],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [] }) }),
    layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 340 } }, { id: "stage", active: "main" }] }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    shared: () => undefined,
    setShared: () => {},
    settings: () => ({}),
    window: () => ({ active: false }),
    run: () => {},
    props: () => world.props ?? {},
    agents: () => world.agents ?? [],
    terminals: () => world.terminals ?? [],
    focused: () => {
      const p = panes.find((x) => world.on && x.terminal === world.on);
      return p ? { pane: p.pane, terminal: p.terminal, shown: null } : null;
    },
    setAgentOrder: () => {},
    openOverlay: () => {},
    closeOverlay: () => {},
    ...world.mock,
  });
  const tasks = [];
  const timers = []; // cx.timer.after's { ms, fn }, in the order they were set
  const cx = { timer: { every() {}, after: (ms, fn) => timers.push({ ms, fn }) }, spawn: (fn) => tasks.push(fn(cx)), sleep: async () => {}, notify() {}, stop_propagation() {}, focus_handle: () => ({ focus() {} }) };
  const view = new Tree();
  view.init({}, cx);
  await Promise.all(tasks);
  // An overlay (world.props) has no git.
  if (view.git) {
    for (const [s, g] of world.spaces) view.git[JSON.stringify([s.machine, s.folder])] = g;
    for (const [folder, g] of Object.entries(world.git ?? {})) view.git[key(folder)] = g;
  }
  // Runs the one-shot timers set so far for `ms` or less, in order, as if
  // their time had come.
  const elapse = (ms = Infinity) => {
    const due = timers.filter((t) => t.ms <= ms);
    timers.splice(0, timers.length, ...timers.filter((t) => t.ms > ms));
    for (const t of due) t.fn(cx);
  };
  return { view, cx, store, tasks, panes, elapse, timers };
}

const drawn = (view, cx, id) => find(view.render(cx), id) !== null;
// Reports a layout to every row, as GPUI would after drawing: each row's
// content `size(key)` high (key: the row's, from its fit box's id).
function layOut(view, cx, size = () => 40) {
  (function walk(el) {
    const [, box] = /^fit-(.*)$/.exec(el?.key ?? "") ?? [];
    if (box !== undefined) el.on.on_size_change?.({ width: 300, height: size(box.replace(/^[ms]:/, "")) });
    for (const k of el?.kids ?? []) if (typeof k === "object") walk(k);
  })(view.render(cx));
}
const slideOf = (view, cx, key) => find(view.render(cx), `slide-m:${key}`)?.style;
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
  const { view, cx, store, elapse } = await start(world);
  assert.deepEqual(press(view, cx, "space-wt1"), [["space.select", { id: "wt1" }]]);
  assert.equal(drawn(view, cx, "ag-t1"), true);
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }]]);
  find(view.render(cx), "fold-wt1").on.on_mouse_down_left({}, cx);
  // Its terminals stay drawn while the fold eases them shut.
  assert.equal(drawn(view, cx, "ag-t1"), true);
  elapse();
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
  assert.deepEqual(spec.props, { target: { id: "wt1" }, plus: false, away: null });
});

test("a space's + shows under the pointer and opens its menu with the two that start something", async () => {
  const { view, cx } = await start(repoWorld());
  assert.equal(drawn(view, cx, "space-add-wt1"), false);
  find(view.render(cx), "space-wt1").on.on_hover(true, cx);
  calls.length = 0;
  find(view.render(cx), "space-add-wt1").on.on_mouse_down_left({}, cx);
  const [spec] = opened();
  assert.deepEqual([spec.mod, spec.props], ["space-menu", { target: { id: "wt1" }, plus: true, away: null }]);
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

test("a chip goes to the next such agent, after the one on screen", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "blocked"), agent("t2", "solar", "blocked")], on: "t1" };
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

test("a click on a sub-agent shows it in its parent's pane; a click on the parent puts it back", async () => {
  const world = { ...repoWorld(), agents: [agent("t1", "wt1", "working")], on: "t1",
    terminals: [{ address: "t1", state: "live", labels: {} }, { address: "t9", parent: "t1", state: "live", labels: {}, name: "explore" }] };
  const { view, cx } = await start(world);
  calls.length = 0;
  find(view.render(cx), "sub-t9").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }], ["terminal.show", { terminal: "t9", pane: "p-t1" }]]);
  assert.deepEqual(opened(), []);
  const shown = await start({ ...world, mock: { focused: () => ({ pane: "p-t1", terminal: "t1", shown: "t9" }) } });
  const tree = shown.view.render(shown.cx);
  assert.equal(find(tree, "sub-t9").style.bg, "t.selected", "its row is the one filled");
  assert.notEqual(find(tree, "ag-t1").style.bg, "t.selected");
  calls.length = 0;
  find(tree, "ag-t1").on.on_click({}, shown.cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }], ["terminal.show", { pane: "p-t1" }]]);
});

test("an agent with a floating shell has a mark that opens it, with the time of what runs there", async () => {
  const float = (program) => ({ address: "t7", state: "live", labels: { "workbench.float": "t1" }, program, title: "npm run dev" });
  const world = (program) => ({ ...repoWorld(), agents: [agent("t1", "wt1"), agent("t2", "solar")], on: "t2", terminals: [{ address: "t1", state: "live", labels: {} }, float(program)] });
  const idle = await start(world({ shell: true, name: "zsh" }));
  const mark = find(idle.view.render(idle.cx), "float-t1");
  assert.deepEqual([texts(mark), mark.tip], [[], "Floating shell: at its prompt"]);
  assert.equal(drawn(idle.view, idle.cx, "float-t2"), false);
  const busy = await start(world({ shell: false, name: "node" }));
  const m = find(busy.view.render(busy.cx), "float-t1");
  assert.deepEqual([texts(m), m.tip], [["<1m"], "Floating shell: npm run dev"]);
  calls.length = 0;
  m.on.on_click({}, busy.cx);
  await Promise.all(busy.tasks);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1" }]]);
  assert.deepEqual(opened().map((s) => [s.kind, s.layout.children[1].content]), [["dialog", { terminal: "t7" }]]);
});

test("a shell's row has a menu: Rename, Send to space, Worktree in a repo, Close", async () => {
  const world = { ...repoWorld(), panes: [shell("p1", "main", `${HOME}/nixos`), shell("p2", "games", `${HOME}/games`)], terminals: [{ address: "t-p1", state: "live", labels: {} }] };
  const { view, cx } = await start(world);
  view.git[key(`${HOME}/games`)] = null;
  const menu = (id) => { calls.length = 0; find(view.render(cx), id).on.on_mouse_down_right({}, cx); return opened()[0].props; };
  assert.deepEqual(menu("pane-p1"), { menu: "t-p1", shell: true, pane: "p1", git: "repo" });
  assert.equal(menu("pane-p2").git, "none");
  assert.deepEqual(await menuLabels(world, { menu: "t-p1", shell: true, pane: "p1", git: "repo" }), ["Rename", "Send to space", "Worktree", "Close"]);
  assert.deepEqual(await menuLabels(world, { menu: "t-p2", shell: true, pane: "p2", git: "none" }), ["Rename", "Send to space", "Close"]);
});

test("a split made elsewhere is zoomed to one terminal; a viewer beside one is left", async () => {
  const two = { ...repoWorld(), on: "t-p1", panes: [shell("p1", "main", HOME), shell("p2", "main", HOME)] };
  const { view, cx } = await start(two);
  view.drawn = Date.now();
  calls.length = 0;
  view.checkNew(cx);
  assert.deepEqual(ran(), [["pane.zoom", { pane: "p1" }]]);
  const viewer = { ...two, panes: [shell("p1", "main", HOME), { pane: "m1", terminal: null, mod: "files", tab: "tab-main" }] };
  const b = await start(viewer);
  calls.length = 0;
  b.view.checkNew(b.cx);
  assert.deepEqual(ran(), []);
});

test("a floating shell whose agent is gone is cleared up, once hc says so and not at the first look", async (t) => {
  let now = 1e6;
  t.mock.method(Date, "now", () => now);
  const asked = [];
  const world = { ...repoWorld(), terminals: [{ address: "t7", state: "live", labels: { "workbench.float": "t1" }, program: { shell: true } }],
    mock: { machines: () => [{ name: null, layout: "ready" }], hc: async (args) => { asked.push(args.join(" ")); return { code: 3, stdout: "", stderr: "" }; },
      exec: async (_c, args) => { asked.push(args.slice(2).join(" ")); return { code: 0, stdout: "", stderr: "" }; } } };
  const { view, cx, tasks } = await start(world);
  asked.length = 0;
  view.checkNew(cx);
  now += 9000;
  view.checkNew(cx);
  await Promise.all(tasks);
  assert.equal(asked.some((a) => a.includes("t7")), false, "the list can lag behind");
  now += 2000;
  view.checkNew(cx);
  await Promise.all(tasks);
  assert.ok(asked.includes("get t1 --json"));
  assert.ok(asked.some((a) => a === "close 1 0 t7"), "ended and removed");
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

test("the agent menu has Floating shell, a line, Rename, Send to space, Worktree, a line, Quit with the app's quit and Close", async () => {
  const { view, cx } = await start(oneAgent());
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_mouse_down_right({}, cx);
  const [spec] = opened();
  assert.equal(spec.height, 6 * 31 + 10 + 2 * 9, "Floating shell, Rename, Send to space, Worktree, Quit, Close and two lines");
  assert.equal(spec.props.git, "repo", "the sidebar knows its folder is a checkout");
  const menu = await start({ ...oneAgent(), props: { ...spec.props, overlay: "ov" } });
  const tree = menu.view.render(menu.cx);
  assert.deepEqual(texts(find(tree, "tm-0")), ["Floating shell", "ctrl-`"]);
  assert.deepEqual(texts(find(tree, "tm-2")), ["Send to space", "▸"]);
  assert.deepEqual(texts(find(tree, "tm-3")), ["Worktree", "▸"]);
  assert.deepEqual(texts(find(tree, "tm-4")), ["Quit", "/quit"]);
  assert.deepEqual(texts(find(tree, "tm-5")), ["Close"]);
  assert.equal(find(tree, "tm-4").arg, undefined);
  assert.ok(JSON.stringify(tree).includes("mods/space-tree/log-out.svg"));
});

test("Quit is off, saying why, while the agent needs you", async () => {
  const { view, cx } = await start({ ...oneAgent("blocked"), props: { menu: "t1", app: "codex", blocked: true, overlay: "ov" } });
  const quit = find(view.render(cx), "tm-4");
  assert.deepEqual(texts(quit), ["Quit", "needs you"]);
  assert.equal(quit.on.on_click, undefined);
});

test("Quit on an idle agent opens the dialog already running; on a working one, asking first", async () => {
  for (const [status, start_] of [["idle", true], ["working", false]]) {
    const { view, cx } = await start({ ...oneAgent(status), props: { menu: "t1", app: "codex", overlay: "ov" } });
    calls.length = 0;
    find(view.render(cx), "tm-4").on.on_click({}, cx);
    assert.deepEqual(calls.map(([n]) => n).filter((n) => n.endsWith("Overlay")), ["closeOverlay", "openOverlay"], "the popup closes first");
    const [spec] = opened();
    assert.deepEqual({ ...spec, height: 0 }, { mod: "space-tree", kind: "dialog", width: 420, height: 0, props: { end: { verb: "quit", address: "t1", start: start_ } } }, status);
  }
});

test("a sub-agent row's right-click opens Quit and Close, 200 wide", async () => {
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
  // The agent menu starts with an item that ends nothing: that one is selected.
  const { view, cx } = await start({ ...oneAgent(), props: { menu: "t1", app: "codex", overlay: "ov" } });
  calls.length = 0;
  for (const key of ["down", "enter"]) find(view.render(cx), "tree-menu").on.on_key_down({ key }, cx);
  assert.deepEqual(opened().map((o) => Object.keys(o.props)), [["rename", "value", "claude"]]);
});

// The labels of the agent menu `props` opens, in order.
async function menuLabels(world, props) {
  const { view, cx } = await start({ ...world, props: { ...props, overlay: "ov" } });
  const tree = view.render(cx);
  const out = [];
  for (let i = 0; find(tree, `tm-${i}`); i++) out.push(texts(find(tree, `tm-${i}`))[0]);
  return out;
}

test("Worktree follows Send to space for Claude Code, Codex and opencode; not for pi", async () => {
  assert.deepEqual(await menuLabels(oneAgent(), { menu: "t1", app: "claude-code", claude: true, git: "repo" }),
    ["Floating shell", "Rename", "Clear", "Compact", "Send to space", "Worktree", "Quit", "Close"]);
  for (const app of ["codex", "opencode"])
    assert.deepEqual(await menuLabels(oneAgent(), { menu: "t1", app, git: "repo" }), ["Floating shell", "Rename", "Send to space", "Worktree", "Quit", "Close"], app);
  assert.deepEqual(await menuLabels(oneAgent(), { menu: "t1", app: "pi", git: "repo" }), ["Floating shell", "Rename", "Send to space", "Close"]);
});

test("the agent menu's git: none hides Worktree, unknown keeps it, and on a machine that is away it is off saying so", async () => {
  // t1 works in games, which the sidebar found is no repo.
  const games = { ...oneAgent(), agents: [agent("t1", "games")] };
  const { view, cx } = await start(games);
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_mouse_down_right({}, cx);
  const none = opened()[0].props;
  // Asked, but git couldn't answer: unknown.
  view.unsure.add(key(`${HOME}/games`));
  calls.length = 0;
  find(view.render(cx), "ag-t1").on.on_mouse_down_right({}, cx);
  const unknown = opened()[0].props;
  assert.deepEqual([none.git, unknown.git], ["none", "unknown"]);
  assert.ok(!(await menuLabels(games, none)).includes("Worktree"));
  assert.ok((await menuLabels(games, unknown)).includes("Worktree"));
  // Unknown on a machine that is away: off, saying why. Known as a repo there: on.
  const away = { ...oneAgent(), mock: { machines: () => [{ name: "nexus", layout: "unavailable" }] } };
  const off = await start({ ...away, props: { menu: "nexus/t1", app: "codex", git: "unknown", overlay: "ov" } });
  const item = find(off.view.render(off.cx), "tm-3");
  assert.deepEqual(texts(item), ["Worktree", "nexus is away"]);
  assert.equal(item.on.on_click, undefined);
  const on = await start({ ...away, props: { menu: "nexus/t1", app: "codex", git: "repo", overlay: "ov" } });
  assert.deepEqual(texts(find(on.view.render(on.cx), "tm-3")), ["Worktree", "▸"]);
  // This computer is never away.
  const here = await start({ ...oneAgent(), mock: { machines: () => [{ name: null, layout: "unavailable" }] }, props: { menu: "t1", app: "codex", git: "unknown", overlay: "ov" } });
  assert.deepEqual(texts(find(here.view.render(here.cx), "tm-3")), ["Worktree", "▸"]);
});

test("Worktree opens pane-menu's popup of checkouts for the agent; → opens a ▸ item, and does nothing on any other", async () => {
  const press = async (...pressed) => {
    const { view, cx } = await start({ ...oneAgent(), props: { menu: "t1", app: "codex", git: "repo", overlay: "ov" } });
    calls.length = 0;
    for (const k of pressed) find(view.render(cx), "tree-menu").on.on_key_down({ key: k }, cx);
    return opened();
  };
  assert.deepEqual(await press("down", "down", "down", "right"),
    [{ mod: "pane-menu", kind: "popup", width: 340, height: 10 + 32 + 6 + 6 * 44 + 9 + 2 * 31 + 50, props: { worktree: { terminal: "t1" } } }]);
  assert.deepEqual((await press("down", "down", "right")).map((o) => Object.keys(o.props)), [["send"]], "Send to space too");
  assert.deepEqual(await press("down", "right"), [], "Rename is no ▸");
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
  assert.deepEqual(lines(view, cx), ["It is working. Closing stops it mid-turn.", "Its terminal ends."]);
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
  assert.deepEqual(lines(view, cx), ["It is working. Closing stops it mid-turn.", "Its terminal ends. This still opens the session:"]);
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

// --- Machines, cards, folding ---

const machineWorld = (extra = {}) => ({
  spaces: [[space("main", "nixos"), git("nixos")], [space("solar", "solar"), git("solar")]],
  agents: [agent("t1", "main")],
  ...extra,
});

test("folding a machine eases its rows shut and then drops them; unfolding eases them back from 0", async () => {
  const { view, cx, store, elapse } = await start(machineWorld({ mock: { settings: () => ({ zoom: 1.25 }) } }));
  // Window px, at zoom 1.25: 40 px as the script writes them.
  layOut(view, cx, () => 50);
  find(view.render(cx), "machine-local").on.on_click({}, cx);
  assert.deepEqual(JSON.parse(store["machines.folded"]), [null]);
  // One frame at the height it starts from, then the transition runs to 0.
  assert.equal(slideOf(view, cx, "sp-main").h, 40);
  assert.ok(slideOf(view, cx, "sp-main").transition.height);
  elapse(16);
  assert.equal(slideOf(view, cx, "sp-main").h, 0);
  assert.equal(drawn(view, cx, "ag-t1"), true);
  elapse();
  assert.equal(drawn(view, cx, "space-main"), false);
  assert.equal(drawn(view, cx, "ag-t1"), false);

  find(view.render(cx), "machine-local").on.on_click({}, cx);
  assert.deepEqual(JSON.parse(store["machines.folded"]), []);
  assert.equal(slideOf(view, cx, "sp-main").h, 0);
  elapse(16);
  assert.equal(slideOf(view, cx, "sp-main").h, 40);
  elapse();
  // At rest a row has no height of its own: its content sets it.
  assert.equal(slideOf(view, cx, "sp-main").h, undefined);
  assert.equal(slideOf(view, cx, "sp-main").transition, undefined);
});

test("a fold's rows go one after another, each for its share of the height: up shutting, down opening", async () => {
  const { view, cx, elapse } = await start(machineWorld());
  const rows = ["gap-main", "sp-main", "main:p-t1", "gap-solar", "sp-solar"];
  const tall = { "main:p-t1": 80 };
  layOut(view, cx, (key) => tall[key] ?? 20);
  const timing = () => rows.map((key) => slideOf(view, cx, key).transition.height);
  const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-6, `${a} vs ${b}`);

  find(view.render(cx), "machine-local").on.on_click({}, cx);
  const shut = timing();
  near(shut.at(-1).delay, 0); // the bottom row first
  for (let i = 0; i < rows.length - 1; i++) near(shut[i + 1].delay + shut[i + 1].duration, shut[i].delay);
  near(shut[0].delay + shut[0].duration, 180);
  elapse();

  find(view.render(cx), "machine-local").on.on_click({}, cx);
  const open = timing();
  near(open[0].delay, 0); // the top row first
  for (let i = 0; i < rows.length - 1; i++) near(open[i].delay + open[i].duration, open[i + 1].delay);
  near(open.at(-1).delay + open.at(-1).duration, 180);
  // Easing out: of two rows as tall, the first to go goes faster.
  assert.ok(open[0].duration < open.at(-1).duration);
  // A taller row takes longer than its neighbours.
  assert.ok(open[2].duration > open[1].duration && open[2].duration > open[3].duration);
});

test("a row never drawn before is measured shut, then eases open to its height", async () => {
  const { view, cx, elapse } = await start(machineWorld({ folded: [null] }));
  assert.equal(drawn(view, cx, "space-main"), false);
  find(view.render(cx), "machine-local").on.on_click({}, cx);
  assert.equal(slideOf(view, cx, "sp-main").opacity, 0);
  assert.equal(slideOf(view, cx, "sp-main").h, 0);
  // The first frame lays its content out under the closed box.
  layOut(view, cx);
  elapse(16);
  assert.equal(slideOf(view, cx, "sp-main").opacity, 1);
  assert.equal(slideOf(view, cx, "sp-main").h, 40);
  assert.ok(slideOf(view, cx, "sp-main").transition.height);
});

test("folding again midway turns the ease round from where it is", async () => {
  const { view, cx, elapse, timers } = await start(machineWorld());
  layOut(view, cx);
  const heading = () => find(view.render(cx), "machine-local");
  heading().on.on_click({}, cx);
  elapse(16);
  assert.equal(slideOf(view, cx, "sp-main").h, 0);
  heading().on.on_click({}, cx);
  // No frame back at 0: the transition runs from wherever it had got to.
  assert.equal(slideOf(view, cx, "sp-main").h, 40);
  assert.deepEqual(timers.map((t) => t.ms > 16), [true, true]);
  // The shutting fold's end finds a newer ease and leaves it alone.
  timers.shift().fn(cx);
  assert.ok(slideOf(view, cx, "sp-main").transition.height);
  elapse();
  assert.equal(slideOf(view, cx, "sp-main").transition, undefined);
  assert.equal(drawn(view, cx, "ag-t1"), true);
});

test("a space's rows are one card in its colour, closed at its last drawn row", async () => {
  const colors = { main: "ansi4", solar: "ansi1" };
  const { view, cx } = await start(machineWorld({ closed: ["sp-solar"], mock: { shared: (k) => (k === "space.colors" ? colors : undefined) } }));
  const tree = view.render(cx);
  const card = (key) => find(tree, `fit-m:${key}`).kids[0].style;
  assert.equal(card("sp-main").bg, "#5b8def0d");
  assert.equal(card("sp-main").border_color, "#5b8def30");
  assert.equal(card("main:p-t1").bg, "#5b8def0d");
  // The space row opens the card; its last terminal closes it.
  assert.equal(card("sp-main").rounded_t, 10);
  assert.equal(card("sp-main").rounded_b, undefined);
  assert.equal(card("main:p-t1").rounded_b, 10);
  // Folded, the space row is the whole card.
  assert.equal(card("sp-solar").bg, "#d9649a0d");
  assert.equal(card("sp-solar").rounded_b, 10);
});

test("the heading of the machine scrolled past is pinned at the top, and the next one pushes it up", async () => {
  for (const zoom of [1, 2]) await pinning(zoom);
});

// Rows report their sizes in window px: at `zoom` 2, twice the px the list
// scrolls by.
async function pinning(zoom) {
  const world = {
    spaces: [[space("main", "nixos"), git("nixos")], [space("far", "far", { machine: "nexus" }), null]],
    mock: {
      machines: () => [{ name: "nexus", layout: "ready" }],
      hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [{ name: "nexus", state: "connected" }] }) }),
      settings: () => ({ zoom }),
    },
  };
  const { view, cx } = await start(world);
  // Rows 40 high: machine-local, gap-main, sp-main, gap-nexus, machine-nexus (at 160), gap-far, sp-far.
  layOut(view, cx, () => 40 * zoom);
  // The list ends at 280 - 100: it scrolls no further than 180.
  const at = (y, content = 280) => {
    view.scroll = { offset: () => ({ x: 0, y }), content_size: () => ({ width: 300, height: content }), viewport_size: () => ({ width: 300, height: 100 }), scroll_to_item() {} };
    const tree = view.render(cx);
    const pin = find(tree, "pinned");
    if (!pin) return null;
    const machine = ["local", "nexus"].find((m) => find(pin, `machine-pin-${m}`));
    return { top: pin.style.top, machine, bg: find(pin, `machine-pin-${machine}`).style.bg };
  };
  assert.equal(at(0), null);
  assert.deepEqual(at(50), { top: 0, machine: "local", bg: "t.chrome" });
  assert.deepEqual(at(140), { top: -20, machine: "local", bg: "t.chrome" });
  assert.deepEqual(at(170), { top: 0, machine: "nexus", bg: "t.chrome" });
  // A wheel step past the end: where the list stopped counts, not the offset.
  assert.deepEqual(at(170, 240), { top: -20, machine: "local", bg: "t.chrome" });
  // The heading in the list is open: no fill of its own.
  assert.equal(find(view.render(cx), "machine-local").style.bg, undefined);
}

// --- Folds of a terminal's children ---

// Root agent t1d6 in space ns with four leads, each with two children; `kids`:
// more terminals, or changes to these by address.
const kid = (address, parent, extra = {}) => ({ address, parent, state: "live", status: "working", labels: {}, name: address, ...extra });
const foldWorld = (extra = {}, kids = {}) => {
  const terms = [{ address: "t1d6", state: "live", labels: {} },
    ...["l1", "l2", "l3", "l4"].flatMap((l) => [kid(l, "t1d6"), kid(`${l}a`, l), kid(`${l}b`, l)])];
  const byAddr = new Map(terms.map((k) => [k.address, k]));
  for (const [address, k] of Object.entries(kids)) byAddr.set(address, k && { ...byAddr.get(address), ...k });
  return { spaces: [[space("ns", "nixos"), git("nixos")]], agents: [agent("t1d6", "ns", "done")],
    terminals: [...byAddr.values()].filter(Boolean), ...extra };
};
const click = (view, cx, id) => find(view.render(cx), id).on.on_click({}, cx);
const subsDrawn = (view, cx) => {
  const ids = [];
  (function walk(el) { if (/^sub-/.test(el?.key ?? "")) ids.push(el.key.slice(4)); for (const k of el?.kids ?? []) if (typeof k === "object") walk(k); })(view.render(cx));
  return ids;
};
const agSlide = (view, cx, a, key) => find(view.render(cx), `slide-a:${a}|${key}`)?.style;

test("a terminal's children start open, at every depth: chevrons down and no pills", async () => {
  const { view, cx, store } = await start(foldWorld());
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l1a", "l1b", "l2", "l2a", "l2b", "l3", "l3a", "l3b", "l4", "l4a", "l4b"]);
  assert.deepEqual(icons(find(view.render(cx), "fold-ag-t1d6")), ["mods/workspace-chrome/chevron-down.svg"]);
  assert.deepEqual(icons(find(view.render(cx), "fold-ag-l1")), ["mods/workspace-chrome/chevron-down.svg"]);
  assert.equal(find(view.render(cx), "count-t1d6"), null);
  assert.equal(store["agents.folded"], undefined);
  // Folded, a pill with how many takes the state mark's place.
  const folded = await start(foldWorld({ shut: ["t1d6"] }));
  assert.deepEqual(subsDrawn(folded.view, folded.cx), []);
  assert.deepEqual(texts(find(folded.view.render(folded.cx), "count-t1d6")), ["4"]);
  assert.equal(find(folded.view.render(folded.cx), "count-t1d6").tip, "4 children · 12 in all");
});

test("the chevron unfolds folded children, eased, each keeping its own fold and count; folding eases them away", async () => {
  const { view, cx, store, elapse } = await start(foldWorld({ shut: ["t1d6", "l1", "l2", "l3", "l4"] }));
  click(view, cx, "fold-ag-t1d6");
  assert.deepEqual(JSON.parse(store["agents.folded"]), ["l1", "l2", "l3", "l4"]);
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l2", "l3", "l4"]);
  // Never drawn before, they are measured shut, then ease open to their height.
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 0);
  layOut(view, cx);
  elapse(16);
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 40);
  assert.ok(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").transition.height);
  elapse();
  // A nested fold's first unfold eases the same way.
  click(view, cx, "fold-ag-l1");
  assert.equal(agSlide(view, cx, "l1", "ns:p-t1d6:l1a").h, 0);
  layOut(view, cx);
  elapse(16);
  assert.equal(agSlide(view, cx, "l1", "ns:p-t1d6:l1a").h, 40);
  assert.ok(agSlide(view, cx, "l1", "ns:p-t1d6:l1a").transition.height);
  elapse();
  click(view, cx, "fold-ag-l1");
  elapse();
  assert.deepEqual(texts(find(view.render(cx), "count-l1")), ["2"]);
  assert.deepEqual(icons(find(view.render(cx), "fold-ag-t1d6")), ["mods/workspace-chrome/chevron-down.svg"]);
  assert.equal(find(view.render(cx), "count-t1d6"), null, "open: no pill");
  layOut(view, cx);
  click(view, cx, "fold-ag-t1d6");
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 40);
  assert.ok(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").transition.height);
  elapse(16);
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 0);
  elapse();
  assert.deepEqual(subsDrawn(view, cx), []);
  click(view, cx, "count-t1d6");
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 0);
  elapse(16);
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 40);
  elapse();
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, undefined);
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").transition, undefined);
});

test("each parent folds on its own, at any depth, and keeps its fold while its own parent is folded", async () => {
  const { view, cx, store, elapse } = await start(foldWorld({ shut: ["l1", "l2", "l3", "l4"] }));
  click(view, cx, "fold-ag-l3");
  elapse();
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l2", "l3", "l3a", "l3b", "l4"]);
  click(view, cx, "fold-ag-t1d6");
  elapse();
  assert.deepEqual(subsDrawn(view, cx), []);
  assert.deepEqual(JSON.parse(store["agents.folded"]), ["l1", "l2", "l4", "t1d6"]);
  click(view, cx, "fold-ag-t1d6");
  elapse();
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l2", "l3", "l3a", "l3b", "l4"]);
});

test("a parent's fold goes row after row as a space's does, and a fold inside it eases with it", async () => {
  const { view, cx, elapse } = await start(foldWorld({ shut: ["l1", "l2", "l4"] }));
  layOut(view, cx, (key) => (key.endsWith(":l2") ? 80 : 20));
  const rows = ["l1", "l2", "l3", "l3a", "l3b", "l4"].map((a) => `ns:p-t1d6:${a}`);
  const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-6, `${a} vs ${b}`);
  click(view, cx, "fold-ag-t1d6");
  const shut = rows.map((key) => agSlide(view, cx, "t1d6", key).transition.height);
  near(shut.at(-1).delay, 0); // the bottom row first
  for (let i = 0; i < rows.length - 1; i++) near(shut[i + 1].delay + shut[i + 1].duration, shut[i].delay);
  near(shut[0].delay + shut[0].duration, 180);
  // l3's children are in both folds: shutting l3 too eases both layers.
  click(view, cx, "fold-ag-l3");
  assert.ok(agSlide(view, cx, "t1d6", rows[3]).transition.height);
  assert.ok(agSlide(view, cx, "l3", rows[3]).transition.height);
  elapse();
  click(view, cx, "fold-ag-t1d6");
  const open = rows.slice(0, 3).concat(rows.slice(5)).map((key) => agSlide(view, cx, "t1d6", key).transition.height);
  near(open[0].delay, 0); // the top row first
  for (let i = 0; i < open.length - 1; i++) near(open[i].delay + open[i].duration, open[i + 1].delay);
});

test("a child that needs you flags the nearest row drawn: its folded parent's pill, box and question", async () => {
  const world = foldWorld({ shut: ["l1", "l2", "l3", "l4"] }, { l3a: { status: "blocked", name: "met-probe", labels: { "agent.ask": "Bash: nix build .#herdr" } } });
  const { view, cx, elapse } = await start(world);
  let tree = view.render(cx);
  assert.equal(find(tree, "count-l3").style.bg, "t.blocked26");
  assert.equal(find(tree, "count-l3").style.text_color, "t.blocked");
  assert.equal(find(tree, "count-l1").style.bg, "t.working26");
  assert.equal(find(tree, "sub-l3").style.border_color, "t.blocked40");
  assert.ok(texts(find(tree, "sub-l3")).includes("met-probe: Bash: nix build .#herdr"));
  // Open, the root shows its own state: done, not the child's.
  assert.equal(find(tree, "ag-t1d6").style.border_color, "t.done40");
  // A click on the question shows the child, not the row's own click.
  calls.length = 0;
  find(tree, "ask-sub-l3").on.on_click({}, cx);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1d6" }], ["terminal.show", { terminal: "l3a", pane: "p-t1d6" }]]);
  // Folded, the root takes the flag.
  click(view, cx, "fold-ag-t1d6");
  elapse();
  tree = view.render(cx);
  assert.equal(find(tree, "count-t1d6").style.bg, "t.blocked26");
  assert.equal(find(tree, "ag-t1d6").style.border_color, "t.blocked40");
  assert.ok(texts(find(tree, "ag-t1d6")).includes("met-probe: Bash: nix build .#herdr"));
  assert.equal(find(tree, "count-t1d6").tip, "4 children · 12 in all · 1 needs you");
  // Root and lead open: only the child's own row is flagged.
  const both = await start({ ...world, shut: ["l1", "l2", "l4"] });
  tree = both.view.render(both.cx);
  assert.equal(find(tree, "sub-l3").style.border_color, undefined);
  assert.equal(find(tree, "sub-l3a").style.border_color, "t.blocked40");
  assert.ok(texts(find(tree, "sub-l3a")).includes("Bash"));
  assert.equal(find(tree, "ask-sub-l3a"), null, "its own question: the row's click");
});

test("an idle subtree's pill is quiet, and a child that failed reads as needing you", async () => {
  const idle = await start(foldWorld({ shut: ["t1d6"], agents: [agent("t1d6", "ns", "idle")] }, Object.fromEntries(["l1", "l2", "l3", "l4"].flatMap((l) => [l, `${l}a`, `${l}b`]).map((a) => [a, { status: "idle" }]))));
  assert.equal(find(idle.view.render(idle.cx), "count-t1d6").style.bg, "t.hover");
  assert.equal(find(idle.view.render(idle.cx), "count-t1d6").style.text_color, "t.muted");
  const { view, cx } = await start(foldWorld({ shut: ["t1d6"] }, { l2b: { status: "error", name: "builder" } }));
  const tree = view.render(cx);
  assert.equal(find(tree, "count-t1d6").style.bg, "t.blocked26");
  // The question line splits it as "<tool>: <what it runs>".
  const words = texts(find(tree, "ag-t1d6"));
  assert.ok(words.includes("builder") && words.includes("error"), words.join("|"));
});

test("closed folds of agents kept by earlier versions are dropped once", async () => {
  const { store } = await start({ ...repoWorld(), closed: ["sp-wt1", "ag-t1"] });
  assert.deepEqual(JSON.parse(store.folded), ["sp-wt1"]);
});

test("a fold is forgotten once nothing is under it or its terminal is gone, but not while its machine is away", async () => {
  const world = foldWorld({ shut: ["l1", "l2", "never", "nexus/t5"], mock: { machines: () => [{ name: null, layout: "ready" }] } });
  const { view, cx, store } = await start(world);
  view.render(cx);
  // l1's children end; l2 ends with its own.
  world.terminals = world.terminals.filter((k) => !["l1a", "l1b", "l2", "l2a", "l2b"].includes(k.address));
  view.render(cx);
  // `never` was never seen with children, so nothing says it is over.
  assert.deepEqual(JSON.parse(store["agents.folded"]), ["never", "nexus/t5"]);
  // l1's children come back: it starts open.
  world.terminals.push(kid("l1a", "l1"));
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l1a", "l3", "l3a", "l3b", "l4", "l4a", "l4b"]);
});

test("a shell's hc children fold under it, and a child with its own pane is drawn there only", async () => {
  const world = { spaces: [[space("s", "nixos"), git("nixos")]],
    panes: [shell("p1", "s", `${HOME}/nixos`), shell("p2", "s", `${HOME}/nixos`, { program: { shell: false, key: "nix", name: "nix" }, title: "nix build" })],
    terminals: [{ address: "t-p1", state: "live", labels: {} }, kid("t-p2", "t-p1", { status: "blocked" }), kid("t9", "t-p1", { status: "idle" })], shut: ["t-p1"] };
  const { view, cx, elapse } = await start(world);
  let tree = view.render(cx);
  assert.equal(find(tree, "pane-p2"), null);
  assert.deepEqual(texts(find(tree, "count-t-p1")), ["2"]);
  assert.equal(find(tree, "count-t-p1").style.bg, "t.blocked26");
  assert.equal(find(tree, "pane-p1").style.border_color, "t.blocked40");
  // The header counts what needs you under a shell too.
  assert.deepEqual(find(tree, "chip-blocked").kids, ["1 needs you"]);
  click(view, cx, "fold-ag-t-p1");
  elapse();
  tree = view.render(cx);
  assert.deepEqual(subsDrawn(view, cx), ["t-p2", "t9"]);
  assert.equal(find(tree, "pane-p2"), null, "drawn once");
  assert.equal(find(tree, "count-t-p1"), null);
});

test("a child row's key holds its address, so the others keep their heights as one ends", async () => {
  const world = foldWorld();
  const { view, cx } = await start(world);
  layOut(view, cx, (key) => ({ "ns:p-t1d6:l2": 70, "ns:p-t1d6:l3": 90 })[key] ?? 20);
  world.terminals = world.terminals.filter((k) => k.address !== "l1");
  layOut(view, cx, (key) => ({ "ns:p-t1d6:l2": 70, "ns:p-t1d6:l3": 90 })[key] ?? 20);
  assert.equal(view.natural["s:ns:p-t1d6:l2"], 70);
  assert.equal(view.natural["s:ns:p-t1d6:l3"], 90);
  assert.ok(find(view.render(cx), "slide-s:ns:p-t1d6:l2"));
});

test("the header still counts a folded grandchild that needs you, and goes to its top agent", async () => {
  const { view, cx } = await start(foldWorld({ shut: ["t1d6"] }, { l4b: { status: "blocked" } }));
  assert.deepEqual(find(view.render(cx), "chip-blocked").kids, ["1 needs you"]);
  calls.length = 0;
  click(view, cx, "chip-blocked");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p-t1d6" }]]);
});

test("what is on screen, folded away, marks the row it is folded under", async () => {
  const { view, cx } = await start(foldWorld({ shut: ["l1", "l2", "l3", "l4"], on: "t1d6", mock: { focused: () => ({ pane: "p-t1d6", shown: "l2b" }) } }));
  const tree = view.render(cx);
  assert.equal(find(tree, "sub-l2").kids.some((k) => k?.style?.w === 2 && k.style.bg === "t.accent"), true);
  assert.equal(find(tree, "sub-l1").kids.some((k) => k?.style?.w === 2), false);
  assert.equal(find(tree, "ag-t1d6").kids.some((k) => k?.style?.w === 2), false, "open: the row is drawn under it");
});

test("an agent a shell started keeps its place in the agents' order, the header, the space's marker and a chip's click", async () => {
  const sp = space("s", "nixos");
  const world = { spaces: [[sp, git("nixos")]], agents: [agent("t-p2", "s", "blocked", { pane: "p2" })],
    panes: [shell("p1", "s", `${HOME}/nixos`), { pane: "p2", terminal: "t-p2", tab: "tab-s", cwd: `${HOME}/nixos`, app: "codex", program: { agent: true }, status: "blocked" }],
    terminals: [{ address: "t-p1", state: "live", labels: {} }, kid("t-p2", "t-p1", { status: "blocked" })] };
  const { view, cx } = await start(world);
  calls.length = 0;
  view.render(cx);
  assert.deepEqual(calls.find(([name]) => name === "setAgentOrder")[1], ["t-p2"]);
  assert.deepEqual(find(view.render(cx), "chip-blocked").kids, ["1 needs you"]);
  calls.length = 0;
  click(view, cx, "chip-blocked");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p2" }], ["pane.zoom", { pane: "p2" }]], "the blocked terminal's own pane, alone");
  // Folded, the space still says something under it needs you.
  const folded = await start({ ...world, closed: ["sp-s"] });
  assert.deepEqual(icons(find(folded.view.render(folded.cx), "space-s")), ["mods/workspace-chrome/chevron-right.svg"]);
  assert.equal(find(folded.view.render(folded.cx), "space-s").kids.some((k) => k?.style?.bg === "t.blocked"), true);
  // A blocked child with no pane of its own: the chip shows it in the shell's.
  const bare = await start({ ...world, agents: [], panes: [world.panes[0]], terminals: [world.terminals[0], kid("t9", "t-p1", { status: "blocked" })] });
  calls.length = 0;
  click(bare.view, bare.cx, "chip-blocked");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p1" }], ["terminal.show", { terminal: "t9", pane: "p1" }]]);
});

test("folds are kept while this computer's layout loads, and dropped for a connected machine that no longer lists them", async () => {
  const loading = await start(foldWorld({ shut: ["t1d6", "l3"], terminals: [], mock: { machines: () => [{ name: null, layout: "loading" }] } }));
  loading.view.render(loading.cx);
  assert.deepEqual(JSON.parse(loading.store["agents.folded"]), ["t1d6", "l3"]);
  const far = foldWorld({ shut: ["t1d6", "nexus/t5"], mock: {
    machines: () => [{ name: "nexus", layout: "ready" }],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [{ name: "nexus", state: "connected" }] }) }),
  } }, { "nexus/t5": { address: "nexus/t5", state: "live", labels: {} }, "nexus/t6": kid("nexus/t6", "nexus/t5") });
  const remote = await start(far);
  remote.view.render(remote.cx);
  far.terminals = far.terminals.filter((k) => !k.address.startsWith("nexus/"));
  remote.view.render(remote.cx);
  assert.deepEqual(JSON.parse(remote.store["agents.folded"]), ["t1d6"]);
  // Asleep, it lists nothing: its folds are kept for when it is back.
  const asleep = await start(foldWorld({ shut: ["t1d6", "nexus/t5"], mock: {
    machines: () => [{ name: "nexus", layout: "ready" }],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [{ name: "nexus", state: "asleep" }] }) }),
  } }));
  asleep.view.render(asleep.cx);
  assert.deepEqual(JSON.parse(asleep.store["agents.folded"]), ["t1d6", "nexus/t5"]);
});

test("a terminal that is its own parent, or a loop of parents, draws without overflowing", async () => {
  const self = await start(foldWorld({ shut: ["l1", "l2", "l3", "l4"] }, { t1d6: { parent: "t1d6" } }));
  assert.ok(drawn(self.view, self.cx, "ag-t1d6"));
  assert.deepEqual(texts(find(self.view.render(self.cx), "count-l1")), ["2"]);
  // l1 and l1a each the other's parent; l1, an agent with a pane, sums up what is under it.
  const loop = await start(foldWorld({ agents: [agent("t1d6", "ns", "done"), agent("l1", "ns")] }, { l1: { parent: "l1a" } }));
  assert.doesNotThrow(() => loop.view.render(loop.cx));
});

test("folding a parent again midway turns its ease round from where it is", async () => {
  const { view, cx, elapse, timers } = await start(foldWorld({ shut: ["l1", "l2", "l3", "l4"] }));
  layOut(view, cx);
  click(view, cx, "fold-ag-t1d6");
  elapse(16);
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 0);
  click(view, cx, "fold-ag-t1d6");
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").h, 40, "no frame back at 0");
  timers.shift().fn(cx);
  assert.ok(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").transition.height);
  elapse();
  assert.equal(agSlide(view, cx, "t1d6", "ns:p-t1d6:l1").transition, undefined);
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l2", "l3", "l4"]);
});

// Shells p1 and p2 each started a blocked agent with a pane of its own (c1 in
// pc1, c2 in pc2), then a blocked top agent `top` in ptop; `shells`: how many
// of the two shells there are.
function cycleWorld(shells) {
  const sp = space("s", "nixos");
  const pane = (id, terminal) => ({ pane: id, terminal, tab: "tab-s", cwd: `${HOME}/nixos`, app: "codex", program: { agent: true }, status: "blocked", focused: false });
  const ids = shells === 2 ? ["1", "2"] : ["1"];
  return { spaces: [[sp, git("nixos")]],
    agents: [...ids.map((i) => agent(`c${i}`, "s", "blocked", { pane: `pc${i}` })), agent("top", "s", "blocked", { pane: "ptop" })],
    panes: [...ids.map((i) => shell(`p${i}`, "s", `${HOME}/nixos`)), pane("ptop", "top"), ...ids.map((i) => pane(`pc${i}`, `c${i}`))],
    terminals: [...ids.flatMap((i) => [{ address: `t-p${i}`, state: "live", labels: {} }, kid(`c${i}`, `t-p${i}`, { status: "blocked" })]),
      { address: "top", state: "live", labels: {} }] };
}
// Clicks the "need you" chip `n` times, focusing each pane it goes to as herdr
// would: the panes it went to, in order.
function cycle(world, view, cx, n) {
  const went = [];
  for (let i = 0; i < n; i++) {
    calls.length = 0;
    click(view, cx, "chip-blocked");
    const [[, { pane }]] = ran();
    went.push(pane);
    world.on = world.panes.find((p) => p.pane === pane).terminal;
  }
  return went;
}

test("a chip's clicks go on past a shell once one of its terminals is on screen", async () => {
  const two = cycleWorld(2);
  const a = await start(two);
  assert.deepEqual(cycle(two, a.view, a.cx, 4), ["pc1", "pc2", "ptop", "pc1"]);
  const one = cycleWorld(1);
  const b = await start(one);
  assert.deepEqual(cycle(one, b.view, b.cx, 3), ["pc1", "ptop", "pc1"]);
});

test("folds survive an app start whose layout is ready before terminals() is filled", async () => {
  // As at a real start: the layout reads ready at once, terminals() lists
  // nothing, then the parent without its children, then everything.
  const full = foldWorld().terminals;
  let layout = "ready";
  const world = foldWorld({ shut: ["l2", "l3", "l4"], terminals: [], mock: { machines: () => [{ name: null, layout }] } });
  const { view, cx, store } = await start(world);
  view.render(cx);
  world.terminals.push(full[0]);
  view.render(cx);
  world.terminals.push(...full.slice(1));
  assert.deepEqual(JSON.parse(store["agents.folded"]), ["l2", "l3", "l4"]);
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l1a", "l1b", "l2", "l3", "l4"]);
  // The core goes away and comes back the same way: still folded.
  layout = "unavailable";
  world.terminals = [];
  view.render(cx);
  layout = "ready";
  view.render(cx);
  world.terminals = full;
  assert.deepEqual(JSON.parse(store["agents.folded"]), ["l2", "l3", "l4"]);
  assert.deepEqual(subsDrawn(view, cx), ["l1", "l1a", "l1b", "l2", "l3", "l4"]);
});

test("a fold seen with children only while its machine wasn't listed is kept once it is listed without them", async () => {
  const full = foldWorld().terminals;
  // Then listed with l1 childless, and with l1 not yet listed at all.
  for (const later of [full.filter((k) => !["l1a", "l1b"].includes(k.address)), []]) {
    let layout = "loading";
    const world = foldWorld({ shut: ["t1d6", "l1"], terminals: [...full], mock: { machines: () => [{ name: null, layout }] } });
    const { view, cx, store } = await start(world);
    view.render(cx);
    layout = "ready";
    world.terminals = later;
    view.render(cx);
    assert.deepEqual(JSON.parse(store["agents.folded"]), ["t1d6", "l1"], `${later.length} listed`);
  }
});

test("the folds kept are the 100 folded last", async () => {
  const old = Array.from({ length: 100 }, (_, i) => `old${i}`);
  const { view, cx, store } = await start(foldWorld({ shut: old }));
  click(view, cx, "fold-ag-t1d6");
  assert.deepEqual(JSON.parse(store["agents.folded"]), [...old.slice(1), "t1d6"]);
});

test("folds are kept while a machine's layout is unavailable, here or on another machine", async () => {
  for (const machines of [[{ name: null, layout: "unavailable" }], []]) {
    const local = await start(foldWorld({ shut: ["t1d6", "l3"], terminals: [], mock: { machines: () => machines } }));
    local.view.render(local.cx);
    assert.deepEqual(JSON.parse(local.store["agents.folded"]), ["t1d6", "l3"], JSON.stringify(machines));
  }
  const remote = await start(foldWorld({ shut: ["t1d6", "nexus/t5"], mock: {
    machines: () => [{ name: null, layout: "ready" }, { name: "nexus", layout: "unavailable" }],
    hc: async () => ({ code: 0, stdout: JSON.stringify({ machines: [{ name: "nexus", state: "connected" }] }) }),
  } }));
  remote.view.render(remote.cx);
  assert.deepEqual(JSON.parse(remote.store["agents.folded"]), ["t1d6", "nexus/t5"]);
});

// Machine metrics: herdr-metrics lines from BrightFalls, two runs 2 s apart.
const SAMPLES = [
  "317901996 257099337 16 31301435392 8056684544 38654701568 1689124864 2.71 0\n",
  "317905362 257102388 16 31301435392 8310059008 38654701568 1689124864 2.65 0\n",
];
// A started view whose window is on screen, with `exec` answering
// herdr-metrics by `answer(on)` and nexus listed as `state`, drawn once
// unless `draw` is false (no sampling before that); `sample()` runs one tick
// and waits for its runs.
async function metered(answer, { state = "connected", world = {}, draw = true } = {}) {
  const hc = async () => ({ code: 0, stdout: JSON.stringify({ machines: [{ name: "nexus", id: "n1", state, version: "0.1.21" }] }) });
  const started = await start({ spaces: [[space("main", "nixos"), git("nixos")]], ...world,
    mock: { hc, machines: () => [{ name: "nexus", layout: "ready" }], exec: async (_cmd, _args, opts) => answer(opts.on), window: () => ({ visible: true, active: true }), ...world.mock } });
  const sample = async () => {
    started.tasks.length = 0;
    started.view.sample(started.cx);
    await Promise.all(started.tasks);
  };
  if (draw) started.view.render(started.cx);
  return { ...started, sample };
}
const samplerRuns = () => calls.filter(([n, cmd]) => n === "exec" && cmd === "herdr-metrics").map(([, , args, opts]) => [args, opts.on, opts.timeout]);

test("a connected machine's heading shows CPU and RAM meters in place of its connection", async () => {
  let n = 0;
  const { view, cx, sample } = await metered(() => ({ code: 0, stdout: SAMPLES[Math.min(n++ >> 1, 1)], stderr: "" }));
  await sample();
  // This computer and nexus, in parallel, each with a timeout under the interval.
  assert.deepEqual(samplerRuns(), [[[], null, 3000], [[], "nexus", 3000]]);
  // One sample: RAM, and CPU waits for the next.
  let status = find(view.render(cx), "machine-status-local");
  assert.deepEqual(texts(status), ["CPU", "—", "RAM", "26%"]);
  await sample();
  status = find(view.render(cx), "machine-status-local");
  assert.deepEqual(texts(status), ["CPU", "9%", "RAM", "27%"]);
  assert.match(status.tip, /^BrightFalls · This computer\nCPU 9% of 16 cores · load 2.65\nRAM 7\.7 \/ 29\.2 GiB \(27%\)\n/);
  assert.deepEqual(texts(find(view.render(cx), "machine-status-nexus")), ["CPU", "9%", "RAM", "27%"]);
  assert.match(find(view.render(cx), "machine-status-nexus").tip, /\nhc 0\.1\.21 · sampled at /);
  // The pinned copy shares it: its key carries the prefix.
  const t = new Proxy({}, { get: (_t, k) => `t.${String(k)}` });
  assert.deepEqual(texts(find(view.machineRow("nexus", view.machines[0], true, false, [], t, true), "machine-status-pin-nexus")), ["CPU", "9%", "RAM", "27%"]);
});

test("a stale sample is drawn dim; one older than 30 s gives way to the connection, saying why", async () => {
  let fail = false;
  const { view, cx, sample } = await metered(() => {
    if (fail) throw new Error("cannot start herdr-metrics: No such file or directory (os error 2)");
    return { code: 0, stdout: SAMPLES[0], stderr: "" };
  });
  await sample();
  view.metrics.local.at -= 20000;
  const dim = find(view.render(cx), "machine-status-local");
  assert.deepEqual(texts(dim), ["CPU", "—", "RAM", "26%"]);
  assert.match(dim.tip, /\(stale\)$/);
  fail = true;
  view.metrics.local.at -= 11000;
  await sample();
  const status = find(view.render(cx), "machine-status-local");
  assert.deepEqual(texts(status), ["This computer"]);
  assert.equal(status.tip, "BrightFalls · This computer\nMetrics unavailable: cannot start herdr-metrics: No such file or directory (os error 2)");
});

test("a host without the sampler keeps its connection text; failing runs back off", async () => {
  const { view, cx, sample } = await metered((on) => (on ? { code: 127, stdout: "", stderr: "" } : { code: 0, stdout: SAMPLES[0], stderr: "" }));
  for (let i = 0; i < 5; i++) await sample();
  const nexus = find(view.render(cx), "machine-status-nexus");
  assert.deepEqual(texts(nexus), ["Connected"]);
  assert.match(nexus.tip, /^Nexus · Connected\nMetrics unavailable: exit 127\nhc 0\.1\.21$/);
  // Three tries, then none until a minute has passed.
  assert.equal(samplerRuns().filter(([, on]) => on === "nexus").length, 3);
});

test("no runs on an unreachable machine, while the window is hidden, or for a sidebar not drawn lately", async () => {
  const { view, cx, sample } = await metered(() => ({ code: 0, stdout: SAMPLES[0], stderr: "" }), { state: "unreachable" });
  await sample();
  assert.deepEqual(samplerRuns().map(([, on]) => on), [null]);
  assert.match(find(view.render(cx), "machine-status-nexus").tip, /^Nexus · Unreachable\nhc 0\.1\.21$/);
  const hidden = await metered(() => ({ code: 0, stdout: SAMPLES[0], stderr: "" }), { world: { mock: { window: () => ({ visible: false }) } } });
  await hidden.sample();
  assert.deepEqual(samplerRuns(), []);
  const unseen = await metered(() => ({ code: 0, stdout: SAMPLES[0], stderr: "" }), { draw: false });
  await unseen.sample();
  assert.deepEqual(samplerRuns(), []);
  const away = await metered(() => ({ code: 0, stdout: SAMPLES[0], stderr: "" }));
  away.view.drawn = Date.now() - 36000;
  await away.sample();
  assert.deepEqual(samplerRuns(), []);
  // Drawing it again starts sampling at once.
  away.view.render(away.cx);
  await Promise.all(away.tasks);
  assert.deepEqual(samplerRuns().map(([, on]) => on), [null, "nexus"]);
});

test("on the rail: a critical machine's tile keeps a dot between samples, and its tooltip the figures", async () => {
  const runs = {};
  // Every run 100 ticks on, none idle: 100 % from the second sample.
  const { view, cx, sample } = await metered((on) => ({ code: 0, stdout: `${100 * (runs[on] = (runs[on] ?? 0) + 1)} 0 4 100 10 0 0 1 0\n`, stderr: "" }),
    { world: { mock: { layout: () => ({ id: "root", children: [{ id: "sidebar", size: { px: 76 } }] }) } } });
  const real = Date.now;
  const t0 = real();
  const at = (s) => { Date.now = () => t0 + s * 1000; };
  try {
    for (const s of [0, 5, 10]) { at(s); await sample(); }
    // Every other tick: 10 s apart.
    assert.equal(samplerRuns().length, 4);
    const tile = () => find(view.render(cx), "rail-local");
    const dot = () => tile().kids.some((k) => k?.style?.bg === "t.blocked" && k.style.size === 6);
    // Fresh until the next sample is due: no blinking dot, no "(stale)".
    for (const s of [13, 19]) {
      at(s);
      assert.equal(dot(), true, `dot at ${s} s`);
      assert.match(tile().tip, /^BrightFalls\nNixOS · 1 space · This computer\nCPU 100% of 4 cores · load 1 — high\n/);
      assert.doesNotMatch(tile().tip, /stale/);
    }
    at(23);
    assert.equal(dot(), false);
  } finally {
    Date.now = real;
  }
});

test("Loading layout wins over the meters", async () => {
  const { view, cx, sample } = await metered(() => ({ code: 0, stdout: SAMPLES[0], stderr: "" }), { world: { mock: { machines: () => [{ name: "nexus", layout: "loading" }] } } });
  await sample();
  assert.deepEqual(texts(find(view.render(cx), "machine-status-nexus")), ["Loading layout"]);
  assert.deepEqual(texts(find(view.render(cx), "machine-status-local")), ["CPU", "—", "RAM", "26%"]);
});

test("a critical value is blocked and semibold; stale, bar and value go dim and plain", async () => {
  const { view, cx, sample } = await metered(() => ({ code: 0, stdout: "0 0 4 100 95 0 0 1 0\n", stderr: "" }));
  await sample();
  // The RAM line: label, track (holding its fill), value.
  const ram = () => find(view.render(cx), "machine-status-local").kids[1];
  const [, track, value] = ram().kids;
  assert.equal(track.style.bg, "t.border");
  assert.equal(track.kids[0].style.bg, "t.blocked");
  assert.equal(track.kids[0].style.w, 27);
  assert.equal(value.style.text_color, "t.blocked");
  assert.equal("font_semibold" in value.style, true);
  view.metrics.local.at -= 20000;
  const [, staleTrack, staleValue] = ram().kids;
  assert.equal(staleTrack.kids[0].style.bg, "t.dim");
  assert.equal(staleValue.style.text_color, "t.dim");
  assert.equal("font_semibold" in staleValue.style, false);
});

test("a machine gone while its run is out leaves no record behind", async () => {
  let view;
  const started = await metered((on) => {
    if (on === "nexus") delete view.metrics.nexus;
    return { code: 0, stdout: SAMPLES[0], stderr: "" };
  });
  view = started.view;
  await started.sample();
  assert.deepEqual(Object.keys(view.metrics), ["local"]);
});

test("a run with no exit status says so", async () => {
  const { view, cx, sample } = await metered((on) => (on ? { code: null, stdout: "", stderr: "" } : { code: 0, stdout: SAMPLES[0], stderr: "" }));
  await sample();
  assert.match(find(view.render(cx), "machine-status-nexus").tip, /\nMetrics unavailable: no exit status\n/);
});

test("a failed run that leaves the sample stale redraws, so the meters dim", async () => {
  let fail = false;
  const { view, cx, sample, timers, elapse } = await metered(() => {
    if (fail) throw new Error("timed out");
    return { code: 0, stdout: SAMPLES[0], stderr: "" };
  });
  const real = Date.now;
  const t0 = real();
  try {
    Date.now = () => t0;
    await sample();
    view.render(cx);
    elapse();
    fail = true;
    // Fresh when drawn, stale now: the figures are the same, the look isn't.
    Date.now = () => t0 + 13000;
    await sample();
    assert.equal(timers.filter((t) => t.ms === 50).length, 1);
  } finally {
    Date.now = real;
  }
});
