import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mock } from "herdr";
import { find } from "gpui-kit";
import StatusBar from "../../mods/status-bar/main.js";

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
// `labels`) focused, after it has looked at git and at the PR. Returns the
// rendered tree and the exec calls' folders.
async function bar(cwd, { app = null, labels = {} } = {}) {
  const pane = { pane: "p4", terminal: "t4", tab: "tab1", cwd, app, status: "idle", program: { shell: true } };
  const space = { id: "s1", active: true, machine: null, folder: "/r/nixos", tabs: [{ id: "tab1" }] };
  const asked = [];
  mock({
    exec: (cmd, args, opts) => { asked.push(opts.cwd); return exec(cmd, args, opts); },
    panes: () => [pane],
    focused: () => ({ pane: "p4", terminal: "t4" }),
    spaces: () => [space],
    terminals: () => [{ address: "t4", labels }],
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

test("another app's labels don't move it", async () => {
  const { tree } = await bar("/r/herdr", { app: "codex", labels: { "agent.dir": "/r/solar" } });
  assert.deepEqual(text(find(tree, "no-pr")), ["no PR for fix-x"]);
});
