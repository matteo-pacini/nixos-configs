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
async function open(terms, appOf, git = null) {
  mock({
    terminals: () => terms,
    panes: () => terms.map((t) => ({ pane: `p_${t.address}`, terminal: t.address, tab: "tab-1", cwd: "/home/u/start",
      app: appOf(t), program: { agent: Boolean(appOf(t)) }, status: "idle" })),
    spaces: () => [{ id: "s1", status: null, tabs: [{ id: "tab-1", status: null, working_since: null }] }],
    exec: async () => (git ? { code: 0, stdout: git, stderr: "" } : { code: 0, stdout: "git=none\n", stderr: "" }),
    keys: () => [],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ tab: "pane", target: { pane: `p_${terms.at(-1).address}`, terminal: terms.at(-1).address }, overlay: "ov" }),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  });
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

test("the longest menu fits: a Claude Code sub-agent's pane in a linked worktree, with Send back, the worktree items, Quit and Close pane", async () => {
  const list = items(await open(sub, () => "claude-code", probe("1")));
  assert.deepEqual(list.map((it) => it.label),
    ["Rename", "Copy herdr context", "Split right", "Split down", "Zoom", "Send to space", "Send right-clicks to pane", "Send back to t1",
      "New worktree", "Open worktree", "Remove worktree", "Quit", "Close pane"]);
  assert.ok(height(list) <= overlay.height, `${height(list)} px of items in a ${overlay.height} px popup`);
});

test("a main checkout off its default branch offers Back to it instead of Remove worktree, and fits", async () => {
  const list = items(await open(sub, () => "claude-code", probe("0")));
  assert.deepEqual(list.slice(8, 11).map((it) => it.label), ["New worktree", "Open worktree", "Back to master"]);
  assert.ok(height(list) <= overlay.height);
});

test("the checkout items act on where the pane works, Claude Code's reported folder included", async () => {
  const view = await open(sub, () => "claude-code", probe("0"));
  for (const label of ["New worktree", "Back to master"]) {
    calls.length = 0;
    view.items().find((it) => it.label === label).act();
    const [, opened] = calls.find((c) => c[0] === "openOverlay");
    assert.equal(opened.props.folder, "/home/u/wt/feat", label);
    assert.equal(opened.props.space, "s1", label);
  }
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
  sleep = async () => ({ code: 0, stdout: "", stderr: "" }), machines = [], gone = false } = {}) {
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
    props: () => ({ worktree: { terminal: address }, overlay: "ov" }),
    openOverlay: () => {},
    closeOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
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
const noteOf = (view) => drawnTexts(view.render({})).find((s) => /^(Starts|No other)/.test(s)) ?? null;
const started = () => calls.filter((c) => c[0] === "run").map((c) => c.slice(1));
const execs = () => calls.filter((c) => c[0] === "exec" && c[1] === "sh").map(([, , args, opts]) => ({ list: args[1].includes("--list--"), args: args.slice(3), opts }));
const settle = () => new Promise((r) => setImmediate(r));

test("Worktree's popup says it is looking, then lists the checkouts: its own first and off, the gone one last and off", async () => {
  let answer;
  const { view, done } = popup({ list: () => new Promise((r) => { answer = r; }) });
  assert.deepEqual(rows(view), [["Looking for worktrees…"], ["New worktree…", "new space"]]);
  assert.equal(view.items()[0].disabled, true);
  answer({ code: 0, stdout: LIST, stderr: "" });
  await done();
  assert.deepEqual(rows(view), [
    ["feat/a", "~/wt/a", "here"],
    ["master", "~/r · 3 changed", "main"],
    ["gone", "~/wt/gone", "folder gone"],
    ["New worktree…", "new space"],
  ]);
  assert.deepEqual(view.items().map((it) => Boolean(it.disabled)), [true, false, true, false]);
  assert.equal(noteOf(view), 'Starts a new Codex as a tab in "nixos". pqkex keeps running where it is.');
  const tree = view.render({});
  assert.deepEqual([find(tree, "pm-0").style.h, find(tree, "pm-3").style.h], [44, 31], "a row with a sub line is 44 high");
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

test("a checkout's row starts the agent's kind there as a new tab in its space, with knownAgents' run", async () => {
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
  assert.deepEqual(rows(view), [["Inside submodule lib", "not supported"], ["New worktree…", "new space"]]);
  assert.equal(noteOf(view), null);
});

test("the note: no other worktrees, or how many older ones still there were left out", async () => {
  const alone = popup({ list: ok(listOf([block("/home/u/wt/a", "feat/a"), block("/home/u/wt/gone", "gone", ["prunable"])])) });
  await alone.done();
  assert.equal(noteOf(alone.view), "No other worktrees yet.");
  const many = Array.from({ length: 12 }, (_, i) => block(`/home/u/wt/${i}`, `b${i}`));
  const crowd = popup({ list: ok(listOf([block("/home/u/wt/a", "feat/a"), ...many, block("/home/u/wt/gone", "gone", ["prunable"])])) });
  await crowd.done();
  assert.equal(noteOf(crowd.view),
    'Starts a new Codex as a tab in "nixos". pqkex keeps running where it is. +3 older worktrees: Open worktree in the pane menu lists all.');
});

test("an agent that has ended: one row saying so", async () => {
  const { view, done } = popup({ gone: true });
  await done();
  assert.deepEqual(rows(view), [["That agent is gone"]]);
});

test("New worktree… opens the worktree dialog with the agent's command, for its space and folder", async () => {
  const { view, done } = popup();
  await done();
  calls.length = 0;
  await view.choose(view.items().length - 1);
  const [, spec] = calls.find((c) => c[0] === "openOverlay");
  assert.deepEqual(spec, { mod: "worktree", kind: "dialog", width: 440, height: 260,
    props: { space: "s1", action: "new", folder: "/home/u/wt/a", argv: ["codex", "--no-daemon"] } });
});

test("the popup opens with nothing selected: Enter starts nothing; → on a row starts it", async () => {
  const { view, cx, done } = popup();
  await done();
  const key = (k) => find(view.render(cx), "pane-menu").on.on_key_down({ key: k }, cx);
  calls.length = 0;
  key("enter");
  await settle();
  assert.deepEqual(started(), []);
  key("down");
  key("down");
  key("right");
  await settle();
  assert.deepEqual(started().map(([cmd, a]) => [cmd, a.folder]), [["tab.new", "/home/u/r"]]);
});
