import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import PaneMenu from "../../mods/pane-menu/main.js";

// Herdr opens the terminal menu at mod.json's overlay size, and a popup is
// only as tall as its items up to that height: past it, the last items are
// cut off. So the height has to hold the longest menu the mod draws.
const { overlay } = JSON.parse(readFileSync(new URL("../../mods/pane-menu/mod.json", import.meta.url), "utf8"));

// As space-tree's menuHeight: 31 an item, the popup's padding, 9 a line.
const ROW = 31;

// MENU_PROBE's answer for a checkout: `linked` "1" for a linked worktree.
const probe = (linked, branch = "feat/x") => ["git=yes", `linked=${linked}`, `branch=${branch}`, "short=abc1234", "repo=nixos", "default=master", ""].join("\n");

// A started menu for a right-click on `terminal`'s pane (the last of
// `terms`). `git`: MENU_PROBE's stdout for the pane's folder, null for not a
// repo. Its items as `render()` draws them.
function handlers(terms, appOf = () => null, git = null) {
  return {
    terminals: () => terms,
    panes: () => terms.map((t) => ({ pane: `p_${t.address}`, terminal: t.address, tab: "tab-1", cwd: "/home/u/start",
      app: appOf(t), program: { agent: Boolean(appOf(t)) }, status: "idle" })),
    spaces: () => [{ id: "s1", status: null, tabs: [{ id: "tab-1", status: null, working_since: null }] }],
    agents: () => terms.filter((t) => appOf(t)).map((t) => ({ address: t.address })),
    exec: async () => (git ? { code: 0, stdout: git, stderr: "" } : { code: 0, stdout: "git=none\n", stderr: "" }),
    keys: () => [],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ tab: "pane", target: { pane: `p_${terms.at(-1).address}`, terminal: terms.at(-1).address }, overlay: "ov" }),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  };
}
async function open(terms, appOf, git = null) {
  mock(handlers(terms, appOf, git));
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new PaneMenu();
  view.init({}, cx);
  await Promise.all(tasks);
  return view;
}

function items(view) {
  const tree = view.render({});
  const out = [];
  for (let i = 0; find(tree, `pm-${i}`); i++) out.push(view.items()[i]);
  return out;
}

const height = (list) => list.length * ROW + 10 + 9 * list.filter((it, i) => it.sep && i > 0).length;
const sub = [
  { address: "t1", state: "live", labels: {} },
  { address: "t6", parent: "t1", name: "helper", state: "live", labels: { "agent.dir": "/home/u/wt/feat" } },
];

test("the longest menu fits: a Claude Code sub-agent's pane in a checkout off its default branch, with Send back, Worktree, Back, Quit and Close", async () => {
  const list = items(await open(sub, () => "claude-code", probe("0")));
  assert.deepEqual(list.map((it) => it.label),
    ["Floating shell", "Rename", "Copy herdr context", "Send to space", "Send right-clicks to program", "Send back to t1",
      "Worktree", "Back to master", "Quit", "Close"]);
  assert.ok(height(list) <= overlay.height, `${height(list)} px of items in a ${overlay.height} px popup`);
});

test("a shell's menu has no floating shell, no Quit, nothing that splits; Close ends it at once", async () => {
  const view = await open([{ address: "t3", state: "live", labels: {}, program: { shell: true } }], () => null, probe("0", "master"));
  assert.deepEqual(items(view).map((it) => it.label), ["Rename", "Send to space", "Send right-clicks to program", "Worktree", "Close"]);
  calls.length = 0;
  items(view).at(-1).act();
  assert.deepEqual(calls.filter((c) => c[0] === "run").map((c) => c.slice(1)), [["pane.close", { pane: "p_t3" }]]);
});

test("Close's hint is the key that closed a pane, not the one that closed a tab", async () => {
  const terms = [{ address: "t3", state: "live", labels: {}, program: { shell: true } }];
  const view = await open(terms, () => null);
  const key = (keys) => ({ section: "global", action: "status-bar.close", keys });
  mock({ ...handlers(terms), keys: () => [key("ctrl-shift-w"), key("ctrl-shift-x")] });
  assert.equal(view.items().at(-1).hint, "ctrl-shift-x");
});

test("for a sub-agent shown in its parent's pane the menu is the sub-agent's, and Close is never the parent's", async () => {
  const terms = [{ address: "t1", state: "live", labels: {} }, { address: "t6", parent: "t1", name: "helper", state: "live", status: "idle", labels: {}, report: { app: "claude-code" }, cwd: "/home/u/start", program: { agent: true } }];
  const view = await open(terms, (t) => (t.address === "t1" ? "claude-code" : null));
  mock({ ...handlers(terms), panes: () => [{ pane: "p_t1", terminal: "t1", tab: "tab-1", cwd: "/home/u/start", app: "claude-code", program: { agent: true } }], props: () => ({ tab: "pane", target: { pane: "p_t1", terminal: "t6" }, overlay: "ov" }) });
  const list = view.items();
  assert.deepEqual(list.map((it) => it.label), ["Floating shell", "Rename", "Send to space", "Send right-clicks to program", "Quit", "Close"]);
  calls.length = 0;
  list.at(-1).act();
  assert.deepEqual(calls.filter((c) => c[0] === "run"), []);
  assert.deepEqual(calls.find((c) => c[0] === "openOverlay")[1].props.end, { verb: "close", address: "t6", start: true });
});

test("a floating shell's menu: its own row, Hide, Close", async () => {
  const view = await open([{ address: "t7", state: "live", labels: { "workbench.float": "t1" } }], () => null);
  const list = items(view);
  assert.deepEqual(list.map((it) => it.label), ["Give it its own row", "Hide", "Close"]);
  calls.length = 0;
  list[1].act();
  assert.deepEqual(calls.filter((c) => ["run", "closeOverlay"].includes(c[0])), [["closeOverlay", "ov"], ["run", "overlay.close", {}]]);
  calls.length = 0;
  list[2].act();
  assert.deepEqual(calls.filter((c) => c[0] === "run"), [["run", "terminal.kill", { terminal: "t7" }]]);
});

test("a linked worktree has Worktree and no Back: the worktree items are in Worktree's popup", async () => {
  const list = items(await open(sub, () => "claude-code", probe("1")));
  assert.deepEqual(list.slice(6, 8).map((it) => it.label), ["Worktree", "Quit"]);
  assert.equal(list[6].sep, true);
});

test("Back acts on where the pane works, Claude Code's reported folder included; Worktree opens the popup space-tree's agent menu opens", async () => {
  const view = await open(sub, () => "claude-code", probe("0"));
  calls.length = 0;
  view.items().find((it) => it.label === "Back to master").act();
  const [, back] = calls.find((c) => c[0] === "openOverlay");
  assert.equal(back.props.folder, "/home/u/wt/feat");
  assert.equal(back.props.space, "s1");
  calls.length = 0;
  view.items().find((it) => it.label === "Worktree").act();
  const [, popup] = calls.find((c) => c[0] === "openOverlay");
  assert.deepEqual([popup.mod, popup.kind, popup.width, popup.props], ["pane-menu", "popup", 340, { worktree: { terminal: "t6" } }]);
  // A shell's popup starts shells.
  const shellView = await open([{ address: "t6", state: "live", labels: {} }], () => null, probe("0"));
  calls.length = 0;
  shellView.items().find((it) => it.label === "Worktree").act();
  assert.deepEqual(calls.find((c) => c[0] === "openOverlay")[1].props, { worktree: { terminal: "t6", shell: true } });
});

test("outside git there are no checkout items", async () => {
  const labels = items(await open(sub, () => "claude-code")).map((it) => it.label);
  assert.ok(!labels.some((l) => /worktree|Back to/.test(l)), labels.join(", "));
});

test("a plain shell's pane is renamed with pane.rename, and its menu fits", async () => {
  const view = await open([{ address: "t6", state: "live", labels: {} }], () => null, probe("0"));
  const list = items(view);
  assert.equal(list[0].label, "Rename");
  calls.length = 0;
  list[0].act();
  assert.deepEqual(calls.filter((c) => c[0] === "run").map((c) => c.slice(1)), [["pane.rename", { pane: "p_t6" }]]);
  assert.ok(height(list) <= overlay.height);
});

// --- Worktree's popup ---

// WORKTREE_PROBE's answer for an agent in /home/u/wt/a: the main checkout,
// its own and one whose folder is gone.
const block = (path, branch, extra = []) => [`worktree ${path}`, "HEAD d289393cafe", branch ? `branch refs/heads/${branch}` : "detached", ...extra, ""];
const listOf = (blocks, refs = [], extra = []) => ["git=yes", "top=/home/u/wt/a", "common=/home/u/r/.git", ...extra, "--list--", ...blocks.flat(), "--refs--", ...refs, ""].join("\n");
const LIST = listOf([block("/home/u/r", "master"), block("/home/u/wt/a", "feat/a"),
  block("/home/u/wt/gone", "gone", ["prunable gitdir file points to non-existent location"])], ["master\t100", "feat/a\t200", "gone\t50"]);
const ok = (stdout) => async () => ({ code: 0, stdout, stderr: "" });
const CODEX = [{ key: "codex", name: "Codex", run: ["codex", "--no-daemon"], installed: true }];

// The popup for Codex agent `address` ("pqkex", in space `space`, "nixos").
// `list` and `dirty`: what the two probes' execs do; `known`: knownAgents';
// `sleep`: what the wait on knownAgents does; `gone`: the agent has ended.
// Returns the view and a promise of its started tasks.
function popup({ address = "t1", space = "s1", list = ok(LIST), dirty = ok("3\t/home/u/r\n0\t/home/u/wt/a\n"), known = async () => CODEX,
  sleep = async () => ({ code: 0, stdout: "", stderr: "" }), machines = [], gone = false, shell = false } = {}) {
  const self = { address, pane: "p1", space, space_name: "nixos", app: "codex", program: { key: "codex", name: "Codex" }, title: "Codex", status: "working" };
  mock({
    agents: () => (gone ? [] : [self]),
    terminals: () => [{ address, name: "pqkex", state: "live", labels: {} }],
    panes: () => [{ pane: "p1", terminal: address, tab: "tab-1", cwd: "/home/u/wt/a", app: "codex", program: { agent: true } }],
    spaces: () => [{ id: space, name: "nixos", tabs: [{ id: "tab-1" }] }],
    exec: async (cmd, args) => (cmd === "sleep" ? sleep() : args[1].includes("--list--") ? list() : dirty()),
    machines: () => machines,
    knownAgents: known,
    shared: () => undefined,
    setShared: () => {},
    settings: () => ({}),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ worktree: { terminal: address, ...(shell ? { shell: true } : {}) }, overlay: "ov" }),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {}, stop_propagation() {} };
  const view = new PaneMenu();
  view.init({}, cx);
  return { view, cx, done: () => Promise.all(tasks) };
}

const drawnTexts = (el) => (typeof el === "string" ? [el] : (el?.kids ?? []).flatMap(drawnTexts));
const rows = (view) => {
  const tree = view.render({});
  const out = [];
  for (let i = 0; find(tree, `pm-${i}`); i++) out.push(drawnTexts(find(tree, `pm-${i}`)).filter(Boolean));
  return out;
};
const noteOf = (view) => drawnTexts(view.render({})).find((s) => /^(Opens|No other)/.test(s)) ?? null;
const started = () => calls.filter((c) => c[0] === "run").map((c) => c.slice(1));
const execs = () => calls.filter((c) => c[0] === "exec" && c[1] === "sh").map(([, , args, opts]) => ({ list: args[1].includes("--list--"), args: args.slice(3), opts }));
const settle = () => new Promise((r) => setImmediate(r));

test("Worktree's popup says it is looking, then lists the checkouts: its own first and off, the gone one last and off", async () => {
  let answer;
  const { view, done } = popup({ list: () => new Promise((r) => { answer = r; }) });
  assert.deepEqual(rows(view), [["Looking for worktrees…"], ["New worktree…"]]);
  assert.equal(view.items()[0].disabled, true);
  answer({ code: 0, stdout: LIST, stderr: "" });
  await done();
  assert.deepEqual(rows(view), [
    ["feat/a", "~/wt/a", "here"],
    ["master", "~/r · 3 changed", "main"],
    ["gone", "~/wt/gone", "folder gone"],
    ["New worktree…"],
    ["Remove this worktree…"],
  ]);
  assert.deepEqual(view.items().map((it) => Boolean(it.disabled)), [true, false, true, false, false]);
  assert.equal(noteOf(view), 'Opens a new Codex in "nixos". pqkex keeps running.');
  const tree = view.render({});
  assert.deepEqual([find(tree, "pm-0").style.h, find(tree, "pm-3").style.h], [44, 31], "a row with a sub line is 44 high");
  // The rows are in the list that scrolls, the rest under it; the field counts them.
  const list = find(tree, "wt-list");
  assert.deepEqual(list.kids.map((k) => k.kids[0].key), ["pm-0", "pm-1", "pm-2"]);
  assert.equal(list.style.max_h, 6 * 44);
  assert.ok(drawnTexts(tree).includes("3 worktrees"));
});

test("the list runs in the agent's folder on its machine within 15 s, the counts within 20 s for the folders still there", async () => {
  for (const [address, on] of [["t1", null], ["nexus/t1", "nexus"]]) {
    const { done } = popup({ address, space: on ? "nexus/s1" : "s1" });
    await done();
    assert.deepEqual(execs(), [
      { list: true, args: [], opts: { cwd: "/home/u/wt/a", on, timeout: 15000 } },
      { list: false, args: ["/home/u/r", "/home/u/wt/a"], opts: { cwd: "/home/u/wt/a", on, timeout: 20000 } },
    ], address);
  }
});

test("counts that fail leave the rows without them", async () => {
  for (const dirty of [async () => { throw new Error("timed out"); }, async () => ({ code: 1, stdout: "", stderr: "boom" })]) {
    const { view, done } = popup({ dirty });
    await done();
    assert.deepEqual(rows(view)[1], ["master", "~/r", "main"]);
  }
});

test("a selection made while it looks is dropped when the list arrives: Enter then starts nothing", async () => {
  let answer;
  const { view, cx, done } = popup({ list: () => new Promise((r) => { answer = r; }) });
  const key = (k) => find(view.render(cx), "pane-menu").on.on_key_down({ key: k }, cx);
  key("down");
  key("down");
  assert.equal(view.at, 1, "New worktree… while it looks");
  answer({ code: 0, stdout: LIST, stderr: "" });
  await done();
  calls.length = 0;
  key("enter");
  await settle();
  assert.deepEqual(started(), []);
  assert.deepEqual(calls.filter((c) => c[0] === "openOverlay"), []);
});

test("a checkout's row starts the agent's kind there in its space, with knownAgents' run", async () => {
  for (const [address, space] of [["t1", "s1"], ["nexus/t1", "nexus/s1"]]) {
    const { view, done } = popup({ address, space });
    await done();
    calls.length = 0;
    await view.choose(1);
    assert.deepEqual(started(), [["tab.new", { space, folder: "/home/u/r", argv: ["codex", "--no-daemon"] }]], address);
    assert.ok(calls.some((c) => c[0] === "closeOverlay"));
  }
});

test("a click before knownAgents answers waits for it; APPS' command only when it fails or is too slow", async () => {
  let answer;
  const slow = popup({ known: () => new Promise((r) => { answer = r; }), sleep: () => new Promise(() => {}) });
  await settle();
  assert.equal(slow.view.items()[1].label, "master", "the list is in; knownAgents isn't");
  const clicked = slow.view.choose(1);
  await settle();
  assert.deepEqual(started(), []);
  answer(CODEX);
  await clicked;
  assert.deepEqual(started().map(([, a]) => a.argv), [["codex", "--no-daemon"]]);

  const failed = popup({ known: async () => { throw new Error("check failed"); } });
  await failed.done();
  calls.length = 0;
  await failed.view.choose(1);
  assert.deepEqual(started().map(([, a]) => a.argv), [["codex"]]);

  let woke;
  const never = popup({ known: () => new Promise(() => {}), sleep: () => new Promise((r) => { woke = r; }) });
  await settle();
  calls.length = 0;
  const waiting = never.view.choose(1);
  await settle();
  assert.deepEqual(started(), [], "waits up to its limit");
  assert.ok(calls.some((c) => c[0] === "exec" && c[1] === "sleep" && c[2][0] === "3"));
  woke({ code: 0, stdout: "", stderr: "" });
  await waiting;
  assert.deepEqual(started().map(([, a]) => a.argv), [["codex"]]);
});

test("a list that can't be had says why: away only for another machine herdr reports so, the folder gone, the time, git's error", async () => {
  const say = async (opts) => {
    const { view, done } = popup(opts);
    await done();
    return rows(view)[0];
  };
  const reject = (message) => async () => { throw new Error(message); };
  const unavailable = [{ name: "nexus", layout: "unavailable" }];
  assert.deepEqual(await say({ address: "nexus/t1", space: "nexus/s1", list: reject("unreachable"), machines: unavailable }),
    ["Couldn't list worktrees", "unreachable", "nexus is away"]);
  assert.deepEqual(await say({ address: "nexus/t1", space: "nexus/s1", list: reject("connection reset") }), ["Couldn't list worktrees", "connection reset"]);
  assert.deepEqual(await say({ list: reject("sh: not found"), machines: [{ name: null, layout: "unavailable" }] }),
    ["Couldn't list worktrees", "sh: not found"], "never away on this computer");
  assert.deepEqual(await say({ list: reject("No such file or directory (os error 2)") }),
    ["Couldn't list worktrees", "No such file or directory (os error 2)", "folder gone"]);
  const now = Date.now;
  let t = 0;
  Date.now = () => (t += 16000);
  try {
    assert.deepEqual(await say({ list: reject("x") }), ["Couldn't list worktrees", "took over 15 s"]);
  } finally {
    Date.now = now;
  }
  assert.deepEqual(await say({ list: async () => ({ code: 128, stdout: "", stderr: "fatal: not a git repository\n" }) }),
    ["Couldn't list worktrees", "git: not a git repository"]);
  assert.deepEqual(await say({ list: ok("git=none\n") }), ["Not in a git repository"]);
});

test("inside a submodule: one row saying it isn't supported, and no note", async () => {
  const { view, done } = popup({ list: ok(listOf([block("/home/u/app/vendor/lib", "master")], [], ["super=/home/u/app"]).replace("top=/home/u/wt/a", "top=/home/u/app/vendor/lib")) });
  await done();
  assert.deepEqual(rows(view), [["Inside submodule lib", "not supported"]]);
  assert.equal(noteOf(view), null);
});

test("the note says when there are no other worktrees; every checkout is listed, however many", async () => {
  const alone = popup({ list: ok(listOf([block("/home/u/wt/a", "feat/a"), block("/home/u/wt/gone", "gone", ["prunable"])])) });
  await alone.done();
  assert.equal(noteOf(alone.view), "No other worktrees yet.");
  const many = Array.from({ length: 12 }, (_, i) => block(`/home/u/wt/${i}`, `b${i}`));
  const crowd = popup({ list: ok(listOf([block("/home/u/wt/a", "feat/a"), ...many, block("/home/u/wt/gone", "gone", ["prunable"])])) });
  await crowd.done();
  assert.equal(crowd.view.items().filter((it) => it.go).length, 14);
  assert.equal(noteOf(crowd.view), 'Opens a new Codex in "nixos". pqkex keeps running.');
});

test("typing filters the rows by branch or folder and drops the selection; ↓ scrolls to the row it selects", async () => {
  const { view, cx, done } = popup();
  await done();
  const key = (k) => find(view.render(cx), "pane-menu").on.on_key_down({ key: k, }, cx);
  const scrolled = [];
  view.scroll = { scroll_to_item: (i) => scrolled.push(i) };
  key("down");
  key("down");
  assert.deepEqual(scrolled, [0, 1]);
  view.input.type("MAS", cx);
  assert.equal(view.at, -1);
  assert.deepEqual(rows(view), [["master", "~/r · 3 changed", "main"], ["New worktree “MAS”…"], ["Remove this worktree…"]]);
  assert.ok(drawnTexts(view.render(cx)).includes("1 of 3"));
  calls.length = 0;
  key("enter");
  await settle();
  assert.deepEqual(started(), [], "nothing selected, and a row matches: Enter starts nothing");
  key("down");
  key("enter");
  await settle();
  assert.deepEqual(started().map(([cmd, a]) => [cmd, a.folder]), [["tab.new", "/home/u/r"]]);
});

test("a name no checkout has: a row says so, New worktree takes the name, and Enter opens it", async () => {
  const { view, cx, done } = popup();
  await done();
  view.input.type("fix-login", cx);
  assert.deepEqual(rows(view), [["No worktree matches “fix-login”"], ["New worktree “fix-login”…"], ["Remove this worktree…"]]);
  calls.length = 0;
  find(view.render(cx), "pane-menu").on.on_key_down({ key: "enter" }, cx);
  await settle();
  await settle();
  const [, spec] = calls.find((c) => c[0] === "openOverlay");
  assert.deepEqual(spec, { mod: "pane-menu", kind: "dialog", width: 440, height: 280,
    props: { create: { space: "s1", folder: "/home/u/wt/a", on: null, repo: "r", branch: "fix-login", argv: ["codex", "--no-daemon"] } } });
});

test("a shell's popup starts a shell: rows and New worktree carry no program, and its note says so", async () => {
  const { view, done } = popup({ shell: true, gone: true });
  await done();
  assert.equal(noteOf(view), 'Opens a new shell in "nixos".');
  calls.length = 0;
  await view.choose(1);
  assert.deepEqual(started(), [["tab.new", { space: "s1", folder: "/home/u/r" }]]);
  const again = popup({ shell: true, gone: true });
  await again.done();
  calls.length = 0;
  await again.view.choose(again.view.items().findIndex((it) => it.fresh));
  assert.equal(calls.find((c) => c[0] === "openOverlay")[1].props.create.argv, undefined);
});

test("Remove this worktree… opens the worktree dialog on the terminal's checkout; a main checkout has none", async () => {
  const { view, done } = popup();
  await done();
  calls.length = 0;
  await view.choose(view.items().findIndex((it) => it.label === "Remove this worktree…"));
  assert.deepEqual(calls.find((c) => c[0] === "openOverlay")[1],
    { mod: "worktree", kind: "dialog", width: 440, height: 260, props: { space: "s1", action: "remove", folder: "/home/u/wt/a" } });
  const main = popup({ list: ok(LIST.replace("top=/home/u/wt/a", "top=/home/u/r")) });
  await main.done();
  assert.equal(main.view.items().some((it) => it.label === "Remove this worktree…"), false);
});

test("an agent that has ended: one row saying so", async () => {
  const { view, done } = popup({ gone: true });
  await done();
  assert.deepEqual(rows(view), [["That agent is gone"]]);
});

test("New worktree… opens pane-menu's dialog with the agent's command, for its space, folder and repo", async () => {
  const { view, done } = popup();
  await done();
  calls.length = 0;
  await view.choose(view.items().findIndex((it) => it.fresh));
  const [, spec] = calls.find((c) => c[0] === "openOverlay");
  assert.deepEqual(spec, { mod: "pane-menu", kind: "dialog", width: 440, height: 280,
    props: { create: { space: "s1", folder: "/home/u/wt/a", on: null, repo: "r", branch: "", argv: ["codex", "--no-daemon"] } } });
});

test("the popup opens with nothing selected: Enter starts nothing; ↓ then Enter starts a row", async () => {
  const { view, cx, done } = popup();
  await done();
  const key = (k) => find(view.render(cx), "pane-menu").on.on_key_down({ key: k }, cx);
  calls.length = 0;
  key("enter");
  await settle();
  assert.deepEqual(started(), []);
  key("down");
  key("down");
  key("enter");
  await settle();
  assert.deepEqual(started().map(([cmd, a]) => [cmd, a.folder]), [["tab.new", "/home/u/r"]]);
});

// --- New worktree's dialog ---

// The dialog for { create }; `exec`: what CREATE's exec does; `settings`:
// settings.json's text. Returns the view, its cx and a promise of its tasks.
function dialog({ exec = ok("Preparing worktree\n/home/u/.herdr/worktrees/r/fix-login\n"), settings = null, argv = ["codex"], on = null } = {}) {
  mock({
    exec,
    readTextFile: async () => settings,
    appHome: () => "/home/u/.config/herdr-app",
    spaces: () => [{ id: "s1", name: "nixos", tabs: [{ id: "tab-1" }] }],
    settings: () => ({}),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ create: { space: "s1", folder: "/home/u/wt/a", on, repo: "r", branch: "fix-login", ...(argv ? { argv } : {}) }, overlay: "dlg" }),
    closeOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new PaneMenu();
  view.init({}, cx);
  return { view, cx, done: () => Promise.all(tasks) };
}

test("the dialog says where the checkout goes and opens it in the space", async () => {
  const { view, cx, done } = dialog();
  await done();
  const words = drawnTexts(view.render(cx));
  assert.ok(words.includes("New worktree of r"));
  assert.ok(words.includes("Opens in “nixos”, on a checkout in ~/.herdr/worktrees/r/. A branch that exists is checked out; a new one starts from here."));
  assert.equal(view.branch.value(), "fix-login", "what was typed in the popup");
});

test("Enter runs CREATE in the folder on its machine with the folder, branch and its slug, then opens the checkout and closes", async () => {
  for (const [on, argv] of [[null, ["codex"]], ["nexus", null]]) {
    const { view, cx, done } = dialog({ on, argv, settings: JSON.stringify({ worktrees: { directory: "/srv/wt" } }) });
    await done();
    view.branch.type("feat/new thing", cx);
    view.branch.submit(cx);
    await done();
    const [, cmd, args, opts] = calls.find((c) => c[0] === "exec");
    assert.equal(cmd, "sh");
    assert.deepEqual(args.slice(3), ["/srv/wt", "feat/new thing", "feat-new-thing"]);
    assert.deepEqual(opts, { cwd: "/home/u/wt/a", on, timeout: 600000 });
    assert.deepEqual(calls.filter((c) => c[0] === "run").map((c) => c.slice(1)),
      [["tab.new", { space: "s1", folder: "/home/u/.herdr/worktrees/r/fix-login", ...(argv ? { argv } : {}) }]]);
    assert.ok(calls.some((c) => c[0] === "closeOverlay" && c[1] === "dlg"));
  }
});

test("Create runs it as Enter does, Cancel closes; both are off while it works", async () => {
  let finish;
  const { view, cx, done } = dialog({ exec: () => new Promise((r) => { finish = r; }) });
  await done();
  find(view.render(cx), "create-go").on.on_click({}, cx);
  assert.ok(calls.some((c) => c[0] === "exec"));
  const tree = view.render(cx);
  assert.equal(find(tree, "create-go").on.on_click, undefined, "off while it works");
  assert.equal(find(tree, "create-cancel").on.on_click, undefined, "closing now would leave the checkout unopened");
  assert.equal(find(tree, "create-go").style.bg, "t.solid");
  assert.equal(find(tree, "create-cancel").style.bg, "t.raised");
  finish({ code: 0, stdout: "/home/u/.herdr/worktrees/r/fix-login\n", stderr: "" });
  await done();
  assert.ok(calls.some((c) => c[0] === "run" && c[1] === "tab.new"));
  const other = dialog();
  await other.done();
  calls.length = 0;
  find(other.view.render(other.cx), "create-cancel").on.on_click({}, other.cx);
  assert.deepEqual(calls.filter((c) => c[0] === "closeOverlay" || c[0] === "exec").map((c) => c.slice(0, 2)), [["closeOverlay", "dlg"]]);
});

test("git's refusal, an empty name or a bad setting stay in the dialog, saying why", async () => {
  const refused = dialog({ exec: async () => ({ code: 128, stdout: "", stderr: "fatal: 'feat/a' is already used by worktree at '/x'\n" }) });
  await refused.done();
  refused.view.branch.submit(refused.cx);
  await refused.done();
  assert.equal(refused.view.error, "'feat/a' is already used by worktree at '/x'");
  assert.equal(refused.view.busy, false);
  assert.equal(calls.some((c) => c[0] === "closeOverlay" || c[0] === "run"), false);
  const empty = dialog();
  await empty.done();
  empty.view.branch.type("  ", empty.cx);
  empty.view.branch.submit(empty.cx);
  assert.equal(empty.view.error, "Type a branch name.");
  assert.equal(calls.some((c) => c[0] === "exec"), false);
  const bad = dialog({ settings: JSON.stringify({ worktrees: { directory: "wt" } }) });
  await bad.done();
  assert.match(bad.view.error, /absolute path/);
  bad.view.branch.submit(bad.cx);
  assert.equal(calls.some((c) => c[0] === "exec"), false, "no folder to make it in");
});
