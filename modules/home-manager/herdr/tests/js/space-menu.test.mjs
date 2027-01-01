import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import SpaceMenu, { menuHeight } from "../../mods/space-menu/main.js";

// A space's menus: its right-click menu, the + on its row, and the popup that
// picks what to start and where.

const H = "/home/u";
const space = { id: "s1", name: "work", machine: null, folder: `${H}/made`, tabs: [{ id: "tab-1" }, { id: "tab-2", active: true }] };
const pane = (n, tab, cwd) => ({ pane: `p${n}`, terminal: `t${n}`, tab, cwd, app: null });
const TWO = [pane(1, "tab-1", `${H}/r/app`), pane(2, "tab-2", `${H}/r/web`)];
const CLAUDE = { key: "claude-code", name: "Claude Code", icon: "icons/claude.svg", installed: true, run: ["claude"] };
const CODEX = { key: "codex", name: "Codex", icon: "icons/codex.svg", installed: true, run: ["codex"] };
const PI = { key: "pi", name: "Pi", icon: "icons/pi.svg", installed: false, run: ["pi"] };

// A started menu with `p` as its props, in a space holding `panes`.
async function start({ props: p = {}, panes = TWO, on = space, exec = async () => ({ code: 1, stdout: "", stderr: "" }) } = {}) {
  const store = {};
  mock({
    spaces: () => [on],
    panes: () => panes,
    terminals: () => panes.map((x) => ({ address: x.terminal, labels: {} })),
    keys: () => [{ section: "global", action: "space.rename", keys: "shift-f2" }],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    settings: () => ({}),
    props: () => ({ target: { id: "s1" }, plus: false, away: null, overlay: "o1", ...p }),
    shared: (k) => store[k],
    setShared: (k, v) => (store[k] = v),
    knownAgents: async () => [CLAUDE, CODEX, PI],
    exec,
    layout: () => ({ id: "root", children: [{ id: "stage", active: "main" }] }),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {}, stop_propagation() {} };
  const view = new SpaceMenu();
  view.init({}, cx);
  await Promise.all(tasks);
  return { view, cx, tasks, store };
}
const ran = () => calls.filter((c) => c[0] === "run").map((c) => c.slice(1));
const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
const shown = (view) => view.items().map((it) => [it.label, it.hint, Boolean(it.disabled)]);

// Clicks the item labelled `label`.
function choose(view, label) {
  const i = view.items().findIndex((it) => it.label === label);
  assert.ok(i >= 0, `${label} is listed`);
  calls.length = 0;
  find(view.render(), `sm-${i}`).on.on_click();
}

test("right-click: what it starts says where, Show all counts, then Rename and Close with their keys", async () => {
  const { view } = await start();
  assert.deepEqual(shown(view), [["New shell", "web", false], ["New agent…", "▸", false], ["Show all", "2", false], ["Rename", "shift-f2", false], ["Close", "", false]]);
  const lines = view.items().filter((it) => it.sep).length;
  assert.equal(menuHeight(false), view.items().length * 31 + 10 + 9 * lines);
});

test("the + has only the two that start something", async () => {
  const { view } = await start({ props: { plus: true } });
  assert.deepEqual(shown(view).map(([l]) => l), ["New shell", "New agent…"]);
  assert.equal(menuHeight(true), 2 * 31 + 10);
});

test("with one terminal Show all is off, saying so; with none New shell starts in the folder the space was made with", async () => {
  const one = await start({ panes: TWO.slice(0, 1) });
  assert.deepEqual(shown(one.view)[2], ["Show all", "only one", true]);
  const none = await start({ panes: [] });
  choose(none.view, "New shell");
  assert.deepEqual(ran(), [["tab.new", { space: "s1", folder: `${H}/made` }]]);
});

test("on a machine that is away what it starts and Show all are off, saying why; Rename and Close stay", async () => {
  const { view } = await start({ props: { away: "asleep" } });
  assert.deepEqual(shown(view), [["New shell", "asleep", true], ["New agent…", "asleep", true], ["Show all", "asleep", true], ["Rename", "shift-f2", false], ["Close", "", false]]);
  assert.equal(find(view.render(), "sm-0").on.on_click, undefined);
});

test("each runs its command on this space; the menu closes first", async () => {
  const { view, store } = await start();
  choose(view, "New shell");
  assert.deepEqual(ran(), [["tab.new", { space: "s1", folder: `${H}/r/web` }]]);
  assert.deepEqual(calls.find((c) => c[0] === "closeOverlay"), ["closeOverlay", "o1"]);
  choose(view, "Rename");
  assert.deepEqual(ran(), [["space.rename", { id: "s1" }]]);
  choose(view, "Close");
  assert.deepEqual(ran(), [["space.close", { id: "s1" }]]);
  choose(view, "New agent…");
  assert.deepEqual(calls.find((c) => c[0] === "openOverlay")[1].props, { pick: { id: "s1" } });
  choose(view, "Show all");
  assert.deepEqual(ran(), [["space.select", { id: "s1" }], ["layout.select", { stack: "stage", child: "overview" }]]);
  assert.equal(store["stage.all"], "s1");
});

const PICK = { props: { pick: { id: "s1" } } };
const zoxide = (found) => async (cmd) => (cmd === "zoxide" ? { code: 0, stdout: found.join("\n") + "\n", stderr: "" } : { code: 1, stdout: "", stderr: "" });
const rows = (view, cx) => [0, 1, 2, 3, 4].map((i) => find(view.render(cx), `folder-${i}`)).filter(Boolean).map(texts);

test("New agent… offers the agents installed and a shell, and the space's folders before the recent ones", async () => {
  const { view, cx } = await start({ ...PICK, exec: zoxide([`${H}/r/app`, `${H}/notes`]) });
  const tree = view.render(cx);
  assert.deepEqual(["kind-claude-code", "kind-codex", "kind-shell", "kind-pi"].map((id) => Boolean(find(tree, id))), [true, true, true, false]);
  assert.deepEqual(rows(view, cx), [["~/r/web", "1 terminal"], ["~/r/app", "1 terminal"], ["~/notes", ""]]);
});

// What was started: a shell, or the agent status-bar was asked to start.
const started = (store) => [...ran().filter(([n]) => n === "tab.new"), ...(store["later.jobs"] ?? []).map((j) => [j.name, ...j.args])];

test("what is picked starts where the row says; an agent through status-bar, as the popup closes", async () => {
  const { view, cx, tasks, store } = await start(PICK);
  const go = async (i) => { calls.length = 0; store["later.jobs"] = []; find(view.render(cx), `folder-${i}`).on.on_click({}, cx); await Promise.all(tasks); return started(store); };
  assert.deepEqual(await go(0), [["startAgent", "s1", `${H}/r/web`, ["claude"], "Claude Code"]]);
  find(view.render(cx), "kind-codex").on.on_click({}, cx);
  assert.deepEqual(await go(1), [["startAgent", "s1", `${H}/r/app`, ["codex"], "Codex"]]);
  find(view.render(cx), "kind-shell").on.on_click({}, cx);
  assert.deepEqual(await go(1), [["tab.new", { space: "s1", folder: `${H}/r/app` }]]);
});

test("a typed path is looked up on the space's machine; one that isn't there keeps the popup open", async () => {
  const asked = [];
  const exec = async (cmd, args, opts) => {
    if (cmd === "zoxide") return { code: 1, stdout: "", stderr: "" };
    asked.push([args.at(-1), opts.on]);
    return args.at(-1) === "~/new" ? { code: 0, stdout: `${H}/new\n`, stderr: "" } : { code: 2, stdout: "", stderr: "" };
  };
  const { view, cx, tasks, store } = await start({ ...PICK, on: { ...space, machine: "nexus" }, exec });
  const type = async (text) => { view.input.set_value(text); calls.length = 0; view.start(0, cx); await Promise.all(tasks); };
  await type("/nope");
  assert.deepEqual([ran(), view.error], [[], "No such folder"]);
  assert.equal(calls.some((c) => c[0] === "closeOverlay"), false);
  await type("~/new");
  assert.deepEqual(started(store), [["startAgent", "s1", `${H}/new`, ["claude"], "Claude Code"]]);
  assert.deepEqual(asked, [["/nope", "nexus"], ["~/new", "nexus"]]);
});
