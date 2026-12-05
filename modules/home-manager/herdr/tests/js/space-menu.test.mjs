import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import SpaceMenu from "../../mods/space-menu/main.js";

// The space menu's home items: Pin writes the space's live place to
// shared("space.homes"), Unpin takes it out, and the worktree items open on
// the space's place, pinned or live.

const HOMES = "space.homes";
const space = { id: "s1", name: "work", machine: null, folder: "/home/u/made", tabs: [{ id: "tab-1" }] };
const panes = [{ pane: "p1", terminal: "t1", tab: "tab-1", cwd: "/home/u/start", app: "claude-code" }];

// A started menu; `homes` is what shared("space.homes") holds. Git is not a
// repo everywhere, so only the items that don't need it decide anything.
async function start(homes) {
  const store = { [HOMES]: homes };
  mock({
    spaces: () => [space],
    panes: () => panes,
    terminals: () => [{ address: "t1", labels: { "agent.dir": "/home/u/live" } }],
    shared: (k) => store[k],
    setShared: (k, v) => { store[k] = v; },
    exec: async () => ({ code: 128, stdout: "", stderr: "fatal: not a git repository" }),
    hc: async () => ({ code: 0, stdout: "{}" }),
    keys: () => [],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ tab: "space", target: { id: "s1" }, overlay: "o1" }),
    closeOverlay: () => {},
    openOverlay: () => {},
    run: () => {},
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new SpaceMenu();
  view.init({}, cx);
  await Promise.all(tasks);
  return { view, store };
}

// Clicks the item labelled `label`.
function choose(view, label) {
  const i = view.items().findIndex((it) => it.label === label);
  assert.ok(i >= 0, `${label} is listed`);
  calls.length = 0;
  find(view.render(), `sm-${i}`).on.on_click();
}

const labels = (view) => view.items().map((it) => it.label);
const PIN = "Pin this checkout as the space’s home";

beforeEach(() => mock({}));

test("an unpinned space offers Pin, which pins its live place, read through the agent's labels", async () => {
  const { view, store } = await start({ other: "/x" });
  assert.equal(labels(view).includes("Unpin"), false);
  choose(view, PIN);
  assert.deepEqual(store[HOMES], { other: "/x", s1: "/home/u/live" });
});

test("a pinned space offers Unpin with the folder's last part, which removes only its own home", async () => {
  const { view, store } = await start({ other: "/x", s1: "/home/u/pinned/" });
  assert.equal(labels(view).includes(PIN), false);
  assert.equal(view.items().find((it) => it.label === "Unpin").hint, "pinned");
  choose(view, "Unpin");
  assert.deepEqual(store[HOMES], { other: "/x" });
});

test("git and the worktree items use the pinned home", async () => {
  const { view } = await start({ s1: "/home/u/pinned" });
  const execs = calls.filter(([n]) => n === "exec");
  assert.ok(execs.length > 0);
  assert.ok(execs.every(([, , , o]) => o.cwd === "/home/u/pinned"));
  view.git = { info: { linked: false } };
  choose(view, "New worktree");
  assert.equal(calls.find(([n]) => n === "openOverlay")[1].props.folder, "/home/u/pinned");
});

test("unpinned, the worktree items use the live place", async () => {
  const { view } = await start(undefined);
  view.git = { info: { linked: false } };
  choose(view, "Open worktree");
  assert.deepEqual(calls.find(([n]) => n === "openOverlay")[1].props, { space: "s1", action: "open", folder: "/home/u/live" });
});

test("Back to the default branch opens the dialog on the pinned home", async () => {
  const { view } = await start({ s1: "/home/u/pinned" });
  view.git = { info: { linked: false } };
  view.probe = { git: "yes", default: "master", branch: "feat" };
  choose(view, "Back to master");
  assert.deepEqual(calls.find(([n]) => n === "openOverlay")[1].props, { space: "s1", folder: "/home/u/pinned" });
});
