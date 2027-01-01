import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import Overview from "../../mods/overview/main.js";

const texts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(texts));
const ran = () => calls.filter(([n]) => n === "run").map(([, name, args]) => [name, args]);

// Show all of space "work": a blocked agent, an idle one with a sub-agent in a
// pane of its own, and a shell.
function start() {
  const w = { child: "overview", focus: "p1", screens: { t2: "building\ndone in 3s\n", t3: "$ ls\nREADME.md\n" } };
  const pane = (n, tab, extra) => ({ pane: `p${n}`, terminal: `t${n}`, tab, cwd: null, app: null, program: { shell: true, name: "zsh" }, ...extra });
  const codex = (name) => ({ app: "codex", name, program: { agent: true, name: "Codex" } });
  mock({
    spaces: () => [{ id: "s", name: "work", active: true, machine: null, tabs: [{ id: "a", active: true }, { id: "b" }, { id: "c" }, { id: "d" }] }],
    panes: () => [pane(3, "c"), pane(1, "a", codex("lead")), pane(2, "b", codex("build")), pane(4, "d", codex("helper")), pane(9, "other")].map((p) => ({ ...p, focused: p.pane === w.focus })),
    terminals: () => [["t1", { labels: { "agent.ask": "Bash: nix build" } }], ["t2"], ["t3"], ["t4", { parent: "t2" }]].map(([address, x]) => ({ address, state: "live", labels: {}, ...x })),
    agents: () => [["t1", "blocked"], ["t2", "idle"], ["t4", "idle"]].map(([address, status]) => ({ address, status, app: "codex" })),
    layout: () => ({ id: "root", children: [{ id: "stage", active: w.child }] }),
    shared: (k) => (k === "stage.all" ? "s" : undefined),
    hc: async (args) => ({ code: 0, stdout: w.screens[args[1]] ?? "", stderr: "" }),
    focused: () => null, settings: () => ({}), keys: () => [], openOverlay: () => {}, machines: () => [],
    run: (name, a) => { if (name === "layout.select") w.child = a.child; },
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
  });
  const tasks = [], focus = [];
  const cx = { focus_handle: () => ({ focus: () => focus.push(1) }), timer: { every() {} }, notify() {}, spawn: (fn) => tasks.push(fn(cx)) };
  const view = new Overview();
  view.init({}, cx);
  return { w, view, cx, tasks, focus };
}

test("a card for each terminal with a row of its own, in the tree's order: its question, else its last lines", async () => {
  const { view, cx, tasks, focus } = start();
  view.tick(cx);
  assert.equal(focus.length, 1, "it takes the keyboard");
  await Promise.all(tasks);
  const tree = view.render(cx);
  assert.deepEqual(texts(tree).slice(0, 3), ["W", "work", "3 terminals"]);
  assert.deepEqual(find(tree, "cards").kids.map((c) => c.key), ["card-p1", "card-p2", "card-p3"]);
  assert.ok(texts(find(tree, "card-p1")).includes("Bash: nix build"));
  assert.equal(find(tree, "card-p1").style.border_color, "t.blocked66");
  const build = texts(find(tree, "card-p2"));
  assert.ok(build.includes("done in 3s") && build.includes("1 under it"), build.join("|"));
  assert.ok(texts(find(tree, "card-p3")).includes("README.md"));
});

test("a click shows that terminal; a right-click opens the menu of its row", () => {
  const { view, cx } = start();
  calls.length = 0;
  find(view.render(cx), "card-p2").on.on_mouse_down_right({}, cx);
  find(view.render(cx), "card-p3").on.on_mouse_down_right({}, cx);
  const menus = calls.filter(([n]) => n === "openOverlay").map(([, o]) => [o.mod, o.props.menu, Boolean(o.props.shell)]);
  assert.deepEqual(menus, [["space-tree", "t2", false], ["space-tree", "t3", true]]);
  assert.deepEqual(ran(), []);
  find(view.render(cx), "card-p2").on.on_click({}, cx);
  assert.deepEqual(ran(), [["layout.select", { stack: "stage", child: "main" }], ["pane.focus", { pane: "p2" }]]);
});

test("another terminal coming on screen underneath puts the cards away", () => {
  const { w, view, cx } = start();
  view.tick(cx);
  calls.length = 0;
  view.tick(cx);
  assert.deepEqual(ran(), []);
  w.focus = "p3";
  view.tick(cx);
  assert.deepEqual(ran(), [["layout.select", { stack: "stage", child: "main" }], ["pane.focus", { pane: "p3" }]]);
});
