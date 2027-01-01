import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import StatusBar from "../../mods/status-bar/main.js";
import { later } from "../../lib/later.js";

const pr464 = { ...JSON.parse(readFileSync(new URL("./fixtures/pr-464.json", import.meta.url), "utf8")), state: "OPEN" };

// Folders and the branch git reports there; a folder not listed isn't a repo.
const REPOS = { "/r/nixos": "master", "/r/herdr": "fix-x", "/r/wt/peek": "feat/peek", "/r/solar": "feat/pv" };
// Branches with an open PR.
const PRS = { "feat/peek": pr464 };

// git and gh as lib/git.js and lib/pr.js call them, answering from REPOS and PRS.
function exec(cmd, args, { cwd }) {
  const ok = (stdout) => ({ code: 0, stdout, stderr: "" });
  const fail = (stderr = "") => ({ code: 1, stdout: "", stderr });
  const branch = REPOS[cwd];
  if (cmd === "env") return PRS[branch] ? ok(JSON.stringify(PRS[branch])) : fail(`no pull requests found for branch "${branch}"`);
  if (args.includes("status")) return branch ? ok(`# branch.oid 3a9e1f2c\n# branch.head ${branch}\n`) : { code: 128, stdout: "", stderr: "fatal: not a git repository" };
  if (args.includes("--show-toplevel")) return ok(`${cwd}\n`);
  if (args.includes("--git-common-dir")) return ok(`${cwd}/.git\n`);
  if (args.includes("get-url")) return ok("git@github.com:ada/repo.git\n");
  return fail();
}

// The bar with the pane at `cwd` (terminal t4, running `app`, labelled
// `labels`) focused, showing its sub-agent `kid` if given, after it has looked at git and at the PR. Returns the
// rendered tree and the exec calls' folders.
async function bar(cwd, { app = null, labels = {}, kid = null } = {}) {
  const pane = { pane: "p4", terminal: "t4", tab: "tab1", cwd, app, status: "idle", program: { shell: true } };
  const space = { id: "s1", active: true, machine: null, folder: "/r/nixos", tabs: [{ id: "tab1", active: true }] };
  const asked = [];
  mock({
    exec: (cmd, args, opts) => { asked.push(opts.cwd); return exec(cmd, args, opts); },
    panes: () => [pane],
    focused: () => ({ pane: "p4", terminal: "t4", shown: kid?.address ?? null }),
    spaces: () => [space],
    terminals: () => [{ address: "t4", labels, state: "live" }, ...(kid ? [{ state: "live", labels: {}, parent: "t4", ...kid }] : [])],
    layout: () => ({ id: "root", children: [{ id: "stage", active: "main" }] }),
    nextCommand: () => new Promise(() => {}),
    window: () => ({ active: false, platform: "linux" }),
    agents: () => [],
    keys: () => [],
    settings: () => ({}),
    theme: () => new Proxy({}, { get: (_, k) => String(k) }),
  });
  const tasks = [];
  const cx = { timer: { every() {} }, spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new StatusBar();
  view.init({}, cx);
  tasks.length = 0; // the loop that waits for keys
  // The first look finds the branch, the second its PR.
  for (let i = 0; i < 2; i++) {
    view.tick(cx);
    await Promise.all(tasks.splice(0));
  }
  return { tree: view.render(), asked };
}

// Every string under `el`, in order.
const text = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(text));

test("a feature branch with a PR: the pane's address, then the PR", async () => {
  const { tree } = await bar("/r/wt/peek");
  assert.deepEqual(text(find(tree, "address")), ["t4"]);
  assert.deepEqual(text(find(tree, "pr")).slice(0, 1), ["PR 464"]);
  assert.equal(find(tree, "no-pr"), null);
});

test("a feature branch with no PR says so", async () => {
  const { tree } = await bar("/r/herdr");
  assert.deepEqual(text(find(tree, "address")), ["t4"]);
  assert.deepEqual(text(find(tree, "no-pr")), ["no PR for fix-x"]);
  assert.equal(find(tree, "pr"), null);
});

test("the default branch: the address only", async () => {
  const { tree } = await bar("/r/nixos");
  assert.deepEqual(text(find(tree, "address")), ["t4"]);
  assert.equal(find(tree, "pr"), null);
  assert.equal(find(tree, "no-pr"), null);
  assert.equal(find(tree, "branch"), null);
});

test("outside git: nothing, not even the address", async () => {
  const { tree } = await bar("/tmp");
  assert.equal(find(tree, "address"), null);
  assert.equal(find(tree, "pr"), null);
  assert.equal(find(tree, "no-pr"), null);
});

test("Claude Code: the folder its status line reports, not the process's", async () => {
  const { tree, asked } = await bar("/r/nixos", { app: "claude-code", labels: { "agent.dir": "/r/solar" } });
  assert.deepEqual(text(find(tree, "no-pr")), ["no PR for feat/pv"]);
  assert.ok(!asked.includes("/r/nixos"));
});

test("a sub-agent shown in the pane: its address and where it works, not its parent's", async () => {
  const { tree } = await bar("/r/nixos", { kid: { address: "t9", cwd: "/r/wt/peek" } });
  assert.deepEqual(find(tree, "address").kids, ["t9"]);
  assert.ok(find(tree, "pr"));
});

test("another app's labels don't move it", async () => {
  const { tree } = await bar("/r/herdr", { app: "codex", labels: { "agent.dir": "/r/solar" } });
  assert.deepEqual(text(find(tree, "no-pr")), ["no PR for fix-x"]);
});

// --- Back, and the keys it takes ---

// A bar over spaces `a` (agent t1, shell t2) and `b` (shell t3). Commands
// change what is on screen; `w.focus` is the terminal with the keyboard.
function stage() {
  const w = { child: "main", on: "t1", focus: "t1", all: null, gone: new Set(), floats: [] };
  const tabOf = { t1: "a1", t2: "a2", t3: "b1" };
  const space = (id, tabs) => ({ id, name: id, active: tabs.includes(tabOf[w.on]), tabs: tabs.map((t) => ({ id: t, active: t === tabOf[w.on] })) });
  mock({
    spaces: () => [space("a", ["a1", "a2"]), space("b", ["b1"])],
    panes: () => Object.keys(tabOf).filter((t) => !w.gone.has(t)).map((t) => ({ pane: `p-${t}`, terminal: t, tab: tabOf[t], name: null, app: t === "t1" ? "codex" : null, program: t === "t1" ? { agent: true, name: "Codex" } : { shell: true, name: "zsh" } })),
    terminals: () => [...["t1", "t2", "t3"].filter((t) => !w.gone.has(t)).map((address) => ({ address, state: "live", labels: {}, name: address === "t1" ? "lead" : null })), ...w.floats],
    agents: () => [{ address: "t1", status: "idle", app: "codex" }],
    focused: () => ({ pane: null, terminal: w.focus }),
    layout: () => ({ id: "root", children: [{ id: "stage", active: w.child }] }),
    shared: (k) => (k === "stage.all" ? w.all : w.jobs), setShared: (k, v) => (k === "stage.all" ? (w.all = v) : (w.jobs = v)),
    run: (name, a) => {
      if (name === "layout.select") w.child = a.child;
      if (name === "pane.focus") w.on = w.focus = a.pane.slice(2);
    },
    openOverlay: () => {}, hc: async () => ({ code: 0, stdout: "", stderr: "" }), nextCommand: () => new Promise(() => {}),
    window: () => ({ active: false, platform: "linux" }), keys: () => [], settings: () => ({}), theme: () => new Proxy({}, { get: (_, k) => String(k) }),
  });
  const view = new StatusBar();
  view.init({}, { timer: { every() {} }, spawn: (fn) => { fn(); }, notify() {} });
  view.render();
  const back = () => find(view.render(), "back");
  const go = (on) => { Object.assign(w, { child: "main", on, focus: on }); view.render(); };
  return { w, view, back, go, label: () => back().kids.flatMap((k) => (typeof k === "string" ? [k] : k.kids ?? [])).filter((k) => typeof k === "string").join("") };
}

test("Back is off at first, then names where it goes, one step at a time", () => {
  const { w, back, go, label } = stage();
  assert.deepEqual([label(), back().on.on_click], ["Back", undefined]);
  go("t2");
  assert.equal(label(), "lead");
  go("t3");
  back().on.on_click();
  assert.equal(w.on, "t2");
  assert.equal(label(), "lead", "going back is no new step");
  back().on.on_click();
  assert.deepEqual([w.on, label()], ["t1", "Back"]);
});

test("Back returns to the cards of Show all, and skips a terminal that has ended", () => {
  const { w, back, go, label } = stage();
  go("t2");
  Object.assign(w, { child: "overview", all: "a" });
  assert.equal(label(), "zsh");
  go("t3");
  assert.equal(label(), "All of a");
  back().on.on_click();
  assert.deepEqual([w.child, w.all], ["overview", "a"]);
  w.gone.add("t2");
  assert.equal(label(), "lead");
});

test("closing the terminal on screen leaves no step back to the one now shown", () => {
  const { w, back, go, label } = stage();
  go("t2");
  w.gone.add("t2");
  go("t1");
  assert.deepEqual([label(), back().on.on_click], ["Back", undefined]);
});

const did = () => calls.filter(([n]) => ["run", "openOverlay"].includes(n)).map(([n, a, b]) => (n === "run" ? [a, b] : [a.mod ?? a.layout.children[1].content.terminal, a.props]));

test("the floating shell's key: opens the agent's, hides the one on screen, and does nothing at a shell", async () => {
  const { w, view, go } = stage();
  w.floats = [{ address: "t7", state: "live", labels: { "workbench.float": "t1" }, program: { shell: true } }];
  calls.length = 0;
  view.command("float");
  await null;
  assert.deepEqual(did(), [["t7", undefined]]);
  w.focus = "t7";
  calls.length = 0;
  view.command("float");
  assert.deepEqual(did(), [["overlay.close", {}]]);
  go("t2");
  calls.length = 0;
  view.command("float");
  assert.deepEqual(did(), []);
});

test("the close key: the floating shell on top, else asks for an agent, else closes the shell; nothing at the cards", () => {
  const { w, view, go } = stage();
  w.floats = [{ address: "t7", state: "live", labels: { "workbench.float": "t1" }, program: { shell: true } }];
  const press = () => { calls.length = 0; view.command("close"); return did(); };
  w.focus = "t7";
  assert.deepEqual(press(), [["terminal.kill", { terminal: "t7" }]]);
  w.focus = "t1";
  assert.deepEqual(press(), [["space-tree", { end: { verb: "close", address: "t1", start: true } }]]);
  go("t2");
  assert.deepEqual(press(), [["pane.close", { pane: "p-t2" }]]);
  Object.assign(w, { child: "overview", all: "a" });
  assert.deepEqual(press(), []);
});

test("the work of a closed menu: each job once, in the order asked", async () => {
  const { w, view } = stage();
  w.floats = ["t1", "t2"].map((t, i) => ({ address: `t${i + 7}`, state: "live", labels: { "workbench.float": t }, program: { shell: true } }));
  later("ownRow", "t8");
  later("openFloat", "t1");
  assert.deepEqual(did(), [["status-bar.later", undefined], ["status-bar.later", undefined]]);
  calls.length = 0;
  view.command("later");
  view.command("later");
  await null;
  assert.deepEqual(did(), [["terminal.keep", { terminal: "t8", place: "tab" }], ["t7", undefined]]);
});

test("every job a menu can ask for is one the bar knows", async () => {
  const { readdirSync } = await import("node:fs");
  const root = new URL("../../", import.meta.url), read = (f) => readFileSync(new URL(f, root), "utf8");
  const asked = [...["lib/rowmenu.js", ...readdirSync(new URL("mods", root)).map((m) => `mods/${m}/main.js`)].map(read).join("").matchAll(/\blater\("(\w+)"/g)].map((m) => m[1]);
  const known = /const LATER = \{(.*)\};/.exec(read("mods/status-bar/main.js"))[1];
  assert.ok(asked.length >= 4);
  for (const name of asked) assert.match(known, new RegExp(`\\b${name}\\b`), name);
});

test("the palette's Files and Changes: show that view of the side panel, switch to it, hide it", () => {
  const { view } = stage();
  const press = (name, panel, active) => {
    mock({ layout: () => ({ id: "root", children: [{ id: "panel", hidden: !panel, children: [{ id: "panel-body", active }] }] }), run: () => {} });
    view.command(name);
    return did();
  };
  const show = (child) => [["layout.select", { stack: "panel-body", child }], ["layout.show", { id: "panel" }]];
  assert.deepEqual(press("files", false, "files"), show("files"));
  assert.deepEqual(press("changes", true, "files"), show("changes"));
  assert.deepEqual(press("changes", true, "changes"), [["layout.hide", { id: "panel" }]]);
  const { palette } = JSON.parse(readFileSync(new URL("../../mods/status-bar/mod.json", import.meta.url), "utf8"));
  assert.deepEqual(palette.map((e) => e.command), ["status-bar.files", "status-bar.changes"]);
});
