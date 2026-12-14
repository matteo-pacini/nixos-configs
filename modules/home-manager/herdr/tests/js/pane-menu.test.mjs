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
