import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import Pane from "../../mods/pane-header/main.js";
import { forget } from "../../mods/pane-header/lib/placegit.js";

// The branch label in a pane's header: what it says in each place a pane can
// work (a main checkout, a linked worktree, detached, outside git), and that
// headers share git.

const H = "/home/u";
// Checkouts git knows, by folder: the repo's common dir, the branch (null:
// detached), the commit, and [behind, ahead] origin/master.
const GIT = {
  [`${H}/r/app`]: { common: `${H}/r/app/.git`, branch: "master", oid: "1111111aaaa", ab: [0, 2] },
  [`${H}/r/app-peek`]: { common: `${H}/r/app/.git`, branch: "feat/peek", oid: "2222222bbbb", ab: [1, 0] },
  [`${H}/r/app-bisect`]: { common: `${H}/r/app/.git`, branch: null, oid: "3f9c2ab0000", ab: [0, 0] },
  [`${H}/r/herdr`]: { common: `${H}/r/herdr/.git`, branch: "fix-x", oid: "4444444dddd", ab: [0, 0] },
};

function git(_cmd, args, { cwd }) {
  const g = GIT[cwd];
  if (!g) return { code: 128, stdout: "", stderr: "fatal: not a git repository (or any of the parent directories): .git" };
  const ok = (stdout) => ({ code: 0, stdout, stderr: "" });
  if (args.includes("status")) return ok(`# branch.oid ${g.oid}\n# branch.head ${g.branch ?? "(detached)"}\n`);
  if (args.includes("--show-toplevel")) return ok(`${cwd}\n`);
  if (args.includes("--git-common-dir")) return ok(`${g.common}\n`);
  if (args.includes("origin/HEAD")) return ok("origin/master\n");
  if (args[0] === "rev-list") return ok(`${g.ab[0]}\t${g.ab[1]}\n`);
  throw new Error(`unexpected git ${args.join(" ")}`);
}

const pane = (id, cwd, extra = {}) => ({ pane: id, terminal: `t${id.slice(1)}`, tab: "tab1", cwd, status: "idle", program: { shell: true, name: "zsh" }, ...extra });

// A space (its first pane decides where it is) and its panes; `labels`:
// terminal address -> its labels.
function setup(ps, labels = {}) {
  let current = null;
  mock({
    spaces: () => [{ id: "s1", active: true, machine: null, folder: `${H}/r/app`, tabs: [{ id: "tab1", active: true }] }],
    layout: () => ({ id: "root", children: [{ id: "stage", active: "main" }] }),
    focused: () => null,
    agents: () => [],
    panes: () => ps,
    terminals: () => ps.map((p) => ({ address: p.terminal, labels: labels[p.terminal] ?? {} })),
    props: () => ({ pane: current }),
    shared: () => undefined,
    exec: async (...a) => {
      if (away) throw new Error("machine away");
      return git(...a);
    },
    window: () => ({ active: true }),
    settings: () => ({}),
    home: () => H,
    run: () => {},
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
  });
  return (id) => {
    const tasks = [];
    const timers = {};
    const cx = { timer: { every: (ms, fn) => { timers[ms] = fn; } }, spawn: (fn) => tasks.push(Promise.resolve().then(() => fn(cx))), notify() { cx.notified = (cx.notified ?? 0) + 1; }, stop_propagation() {} };
    const view = new Pane();
    current = id;
    view.init({}, cx);
    return {
      cx,
      async tick() {
        current = id;
        timers[1000](cx);
        await Promise.all(tasks.splice(0));
      },
      render() {
        current = id;
        return view.render(cx);
      },
    };
  };
}

// Every string under `el`, in order, and the icons' paths.
const text = (el) => (typeof el === "string" ? el : (el?.kids ?? []).map(text).join(""));
const icons = (el) => (el?.kind === "svg" ? [el.arg] : (el?.kids ?? []).flatMap(icons));

async function header(ps, id, labels) {
  const view = setup(ps, labels)(id);
  await view.tick();
  const tree = view.render();
  return { label: find(tree, `ph-branch-${id}`), dir: text(find(tree, `ph-dir-${id}`)), view };
}

// exec rejects, as it does when the machine is away.
let away = false;

beforeEach(() => {
  forget();
  away = false;
});

const anchor = pane("p1", `${H}/r/app`);

test("a main checkout: the quiet label with the branch icon", async () => {
  const { label, dir, view } = await header([anchor], "p1");
  assert.equal(text(label), "master↑2");
  assert.deepEqual(icons(label), ["mods/workspace-chrome/git-branch.svg"]);
  assert.equal(dir, "~/r/app");
  assert.ok(view.cx.notified > 0);
});

test("a linked worktree: the compare icon", async () => {
  const { label } = await header([anchor, pane("p2", `${H}/r/app-peek`)], "p2");
  assert.equal(text(label), "feat/peek↓1");
  assert.deepEqual(icons(label), ["mods/workspace-chrome/git-compare.svg"]);
});

test("another repo: the branch on the label, the repo's name in its tooltip", async () => {
  const { label } = await header([anchor, pane("p3", `${H}/r/herdr`)], "p3");
  assert.equal(text(label), "fix-x");
  assert.deepEqual(icons(label), ["mods/workspace-chrome/git-branch.svg"]);
  assert.match(label.tip, /^herdr · fix-x\n/);
});

test("a detached checkout shows the short commit", async () => {
  const { label } = await header([anchor, pane("p4", `${H}/r/app-bisect`)], "p4");
  assert.equal(text(label), "@ 3f9c2ab");
});

test("outside a repo: no label, the folder alone", async () => {
  const { label, dir } = await header([anchor, pane("p5", "/tmp/x")], "p5");
  assert.equal(label, null);
  assert.equal(dir, "/tmp/x");
});

test("a Claude Code pane is labelled where its status line says it works", async () => {
  const claude = pane("p6", `${H}/r/app`, { app: "claude-code", program: { agent: true, name: "Claude Code" } });
  const { label, dir } = await header([anchor, claude], "p6", { t6: { "agent.dir": `${H}/r/herdr` } });
  assert.equal(text(label), "fix-x");
  assert.equal(dir, "~/r/herdr");
});

test("two headers on one place run git there once", async () => {
  const make = setup([anchor, pane("p7", `${H}/r/app`)]);
  const a = make("p1"), b = make("p7");
  await Promise.all([a.tick(), b.tick()]);
  await a.tick();
  await b.tick();
  const runs = calls.filter(([n, , args]) => n === "exec" && args.includes("status"));
  assert.equal(runs.length, 1);
  assert.equal(text(find(b.render(), "ph-branch-p7")), "master↑2");
});

test("close is the only button; it keeps its place, and acts only while the header is hovered", async () => {
  const view = setup([anchor])("p1");
  await view.tick();
  const ids = ["ph-x-p1"];
  let tree = view.render();
  assert.ok(ids.every((id) => find(tree, id)), "laid out while not hovered");
  calls.length = 0;
  find(tree, "ph-x-p1").on.on_click({}, view.cx);
  assert.deepEqual(calls.filter(([n]) => n === "run"), []);
  tree.on.on_hover(true, view.cx);
  tree = view.render();
  find(tree, "ph-x-p1").on.on_click({}, view.cx);
  assert.deepEqual(calls.filter(([n]) => n === "run"), [["run", "pane.close", { pane: "p1" }]]);
});

// A turn: the pane works, then stops; `during` runs while it works.
async function turn(ps, view, during) {
  ps[0] = { ...anchor, status: "working" };
  await view.tick();
  during();
  ps[0] = anchor;
  await view.tick();
}

test("a finished turn looks again", async () => {
  const ps = [anchor];
  const view = setup(ps)("p1");
  await view.tick();
  try {
    await turn(ps, view, () => { GIT[`${H}/r/app`].branch = "next"; });
    assert.equal(text(find(view.render(), "ph-branch-p1")), "next↑2");
  } finally {
    GIT[`${H}/r/app`].branch = "master";
  }
});

test("a machine away keeps what the label showed", async () => {
  const ps = [anchor];
  const view = setup(ps)("p1");
  await view.tick();
  await turn(ps, view, () => { away = true; });
  assert.equal(text(find(view.render(), "ph-branch-p1")), "master↑2");
});
