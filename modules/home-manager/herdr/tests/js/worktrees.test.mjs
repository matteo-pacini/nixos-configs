import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { mock } from "herdr";
import { sh } from "../../lib/back.js";
import { WORKTREE_PROBE, DIRTY_PROBE, CREATE, parseWorktrees, parseDirty, occupants, worktreeRows, matches, probeFailure, worktreesDir, repoName, slug } from "../../lib/worktrees.js";

// The probes run for real: exec is sh/git in throwaway repos, with no user or
// system git config.
let home;
const env = () => ({
  PATH: process.env.PATH, HOME: home, GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: join(home, "gitconfig"),
  GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t",
});
function git(cwd, ...args) {
  const r = spawnSync("git", args, { cwd, env: env(), encoding: "utf8" });
  if (r.status !== 0) throw new Error(`git ${args.join(" ")}: ${r.stderr}`);
  return r.stdout.trim();
}
const commit = (cwd, file) => { writeFileSync(join(cwd, file), file); git(cwd, "add", file); git(cwd, "commit", "-qm", file); };

// git gives real paths (macOS's tmpdir is under a symlink), so the home is one.
function fresh() {
  home = realpathSync(mkdtempSync(join(tmpdir(), "wt-")));
  writeFileSync(join(home, "gitconfig"), "[init]\n\tdefaultBranch = master\n[advice]\n\tdetachedHead = false\n[protocol \"file\"]\n\tallow = always\n");
}

// repo/ on master, and its worktrees: wt/a (feat/a, a sub folder), wt/det
// (detached), wt/lr (locked, with a reason), wt/l (locked, without), wt/gone
// (its folder deleted: prunable); git lists them main first, then by path.
function repo() {
  fresh();
  const main = join(home, "repo");
  mkdirSync(main);
  git(main, "init", "-q");
  commit(main, "a");
  git(main, "worktree", "add", "-q", "-b", "feat/a", join(home, "wt/a"));
  mkdirSync(join(home, "wt/a/sub"));
  git(main, "worktree", "add", "-q", "--detach", join(home, "wt/det"));
  git(main, "worktree", "add", "-q", "-b", "lr", join(home, "wt/lr"));
  git(main, "worktree", "lock", "--reason", "on a usb disk", join(home, "wt/lr"));
  git(main, "worktree", "add", "-q", "-b", "l", join(home, "wt/l"));
  git(main, "worktree", "lock", join(home, "wt/l"));
  git(main, "worktree", "add", "-q", "-b", "gone", join(home, "wt/gone"));
  rmSync(join(home, "wt/gone"), { recursive: true });
  return main;
}

beforeEach(() => {
  mock({
    exec: async (cmd, args, { cwd }) => {
      const r = spawnSync(cmd, args, { cwd, env: env(), encoding: "utf8" });
      return { code: r.status, stdout: r.stdout, stderr: r.stderr };
    },
  });
});

const probe = async (cwd) => {
  const r = await sh(WORKTREE_PROBE, cwd, null);
  assert.equal(r.code, 0, r.stderr);
  return parseWorktrees(r.stdout);
};
const byPath = (wt) => Object.fromEntries(wt.list.map((w) => [w.path.slice(home.length + 1), w]));

test("the list: branch, detached, locked with and without a reason, prunable; main is the first; current is the checkout at top", async () => {
  const main = repo();
  // A tag named as a branch: the branch still has its time.
  git(main, "tag", "lr");
  const wt = await probe(join(home, "wt/a/sub"));
  assert.equal(wt.top, join(home, "wt/a"));
  assert.equal(wt.common, join(main, ".git"));
  assert.equal(wt.super, "");
  const w = byPath(wt);
  assert.deepEqual(Object.keys(w), ["repo", "wt/a", "wt/det", "wt/gone", "wt/l", "wt/lr"]);
  assert.deepEqual([w.repo.branch, w.repo.main, w.repo.current], ["master", true, false]);
  assert.deepEqual([w["wt/a"].branch, w["wt/a"].main, w["wt/a"].current], ["feat/a", false, true]);
  assert.equal(w["wt/det"].branch, null);
  assert.equal(w["wt/det"].sha, git(main, "rev-parse", "HEAD"));
  assert.deepEqual([w["wt/lr"].locked, w["wt/l"].locked, w["wt/a"].locked], ["on a usb disk", "", null]);
  assert.equal(typeof w["wt/gone"].prunable, "string");
  assert.equal(w["wt/a"].prunable, null);
  assert.ok(w["wt/a"].at > 0, "a branch's last commit time");
  assert.ok(w["wt/lr"].at > 0, "a branch with a tag of its name");
  assert.equal(w["wt/det"].at, 0);
});

test("a bare repo with worktrees: the bare one isn't listed and no checkout is main", async () => {
  fresh();
  const seed = join(home, "seed");
  mkdirSync(seed);
  git(seed, "init", "-q");
  commit(seed, "a");
  git(home, "clone", "-q", "--bare", seed, join(home, "p/.bare"));
  git(join(home, "p/.bare"), "worktree", "add", "-q", join(home, "p/master"), "master");
  git(join(home, "p/.bare"), "worktree", "add", "-q", "-b", "x", join(home, "p/x"));
  const wt = await probe(join(home, "p/x"));
  assert.deepEqual(wt.list.map((w) => [w.path.slice(home.length + 1), w.main, w.current]), [["p/master", false, false], ["p/x", false, true]]);
});

test("outside git: git=none; inside a submodule: super names the checkout around it", async () => {
  fresh();
  mkdirSync(join(home, "plain"));
  assert.deepEqual(await probe(join(home, "plain")), { git: "none" });
  const lib = join(home, "lib");
  mkdirSync(lib);
  git(lib, "init", "-q");
  commit(lib, "l");
  const app = join(home, "app");
  mkdirSync(app);
  git(app, "init", "-q");
  commit(app, "a");
  git(app, "submodule", "add", "-q", lib, "vendor/lib");
  const wt = await probe(join(app, "vendor/lib"));
  assert.equal(wt.super, app);
  assert.equal(wt.top, join(app, "vendor/lib"));
});

test("a failing list exits non-zero with git's error", async () => {
  fresh();
  const main = join(home, "r");
  mkdirSync(main);
  git(main, "init", "-q");
  const bad = await sh(WORKTREE_PROBE.replace("git worktree list --porcelain", "git worktree list --nope"), main, null);
  assert.notEqual(bad.code, 0);
  assert.match(bad.stderr, /nope/);
});

test("the changed-file counts, per folder, 0 where nothing changed", async () => {
  repo();
  writeFileSync(join(home, "wt/a/new"), "x");
  writeFileSync(join(home, "wt/a/a"), "changed");
  const folders = [join(home, "repo"), join(home, "wt/a")];
  const r = await sh(DIRTY_PROBE, home, null, folders);
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual([...parseDirty(r.stdout)], [[folders[0], 0], [folders[1], 2]]);
});

// --- Rows ---

const w = (path, extra = {}) => ({ path, sha: "d289393cafe", branch: path.split("/").pop(), locked: null, prunable: null, main: false, current: false, at: 0, ...extra });

test("an agent counts for the deepest checkout holding its folder, whole folders only, on its machine, never itself", () => {
  const list = [w("/r", { main: true }), w("/r/wt/a"), w("/r/wt/ab")];
  const agents = [
    { address: "t1", pane: "p1", app: "codex", title: "self" },
    { address: "t2", pane: "p2", app: "codex", title: "deep" },
    { address: "t3", pane: "p3", app: "codex", title: "ab" },
    { address: "t4", pane: "p4", app: "codex", title: "top" },
    { address: "nexus/t5", pane: "nexus/p5", app: "codex", title: "far" },
    { address: "t6", pane: "gone", app: "claude-code", title: "x" },
    { address: "t7", pane: "p7", app: "codex", title: "beside" },
  ];
  const panes = [
    { pane: "p1", cwd: "/r/wt/a" },
    { pane: "p2", cwd: "/r/wt/a/src" },
    { pane: "p3", cwd: "/r/wt/ab" },
    { pane: "p4", cwd: "/r/docs" },
    { pane: "nexus/p5", cwd: "/r/wt/a" },
    { pane: "p7", cwd: "/r/wt/a-old" },
  ];
  // t6 has no pane: its terminal's labels say where Claude Code works.
  const terms = [{ address: "t6", name: "lone", cwd: "/elsewhere", labels: { "agent.dir": "/r/wt/a" }, report: { app: "claude-code" } }];
  const occ = occupants(list, { agents, panes, terms, self: "t1", on: null });
  assert.deepEqual(Object.fromEntries(occ), { "/r/wt/a": ["deep", "lone"], "/r/wt/ab": ["ab"], "/r": ["top", "beside"] });
  assert.deepEqual(Object.fromEntries(occupants(list, { agents, panes, terms, self: "t1", on: "nexus" })), { "/r/wt/a": ["far"] });
});

test("a folder under macOS's /tmp counts for its /private/tmp checkout", () => {
  const occ = occupants([w("/private/tmp/x")], { agents: [{ address: "t2", pane: "p2", title: "a" }], panes: [{ pane: "p2", cwd: "/tmp/x/src" }], terms: [], self: "t1", on: null });
  assert.deepEqual(Object.fromEntries(occ), { "/private/tmp/x": ["a"] });
});

test("rows: the current one, main, the rest newest first, the gone last; hints in that order; the sub line", () => {
  const list = [
    w("/home/u/r", { branch: "master", main: true, locked: "" }),
    w("/home/u/wt/old", { at: 1 }),
    w("/home/u/wt/gone", { prunable: "gitdir file points to non-existent location", at: 9 }),
    w("/home/u/wt/new", { at: 5, locked: "usb" }),
    w("/home/u/wt/det", { branch: null, at: 0 }),
    w("/home/u/wt/me", { current: true, locked: "" }),
  ];
  const occ = new Map([["/home/u/wt/new", ["cifix"]], ["/home/u/r", ["a", "b"]]]);
  const rows = worktreeRows(list, occ, new Map([["/home/u/r", 3]]));
  assert.deepEqual(rows.map((r) => [r.label, r.hint, r.disabled]), [
    ["me", "here", true],
    ["master", "main", false],
    ["new", "locked", false],
    ["old", "", false],
    ["@ d289393", "", false],
    ["gone", "folder gone", true],
  ]);
  assert.deepEqual(rows.map((r) => r.sub), [
    "~/wt/me", "~/r · 3 changed · in use by 2 agents", "~/wt/new · in use by cifix", "~/wt/old", "~/wt/det", "~/wt/gone",
  ]);
  // Before the counts arrive, no "changed".
  assert.equal(worktreeRows(list, new Map(), null)[1].sub, "~/r");
});

test("every checkout is a row, however many", () => {
  const list = Array.from({ length: 14 }, (_, i) => w(`/wt/${i}`, { at: i, main: i === 0 }));
  list[3].current = true;
  const rows = worktreeRows(list, new Map(), null);
  assert.equal(rows.length, 14);
  assert.deepEqual(rows.slice(0, 3).map((r) => r.label), ["3", "0", "13"]);
  assert.equal(rows.at(-1).label, "1");
});

test("what is typed matches a row's branch or its folder's name, case ignored; nothing typed matches all", () => {
  const row = { label: "feat/Auth-x", path: "/home/u/.herdr/worktrees/app/login-fix" };
  for (const q of ["", "  ", "auth", "AUTH", "feat/", "login", " fix "]) assert.equal(matches(row, q), true, q);
  for (const q of ["home", "worktrees", "app", "zzz"]) assert.equal(matches(row, q), false, q);
});

test("the worktrees folder: settings.json's, else ~/.herdr/worktrees; refused unless absolute or under ~/", () => {
  assert.equal(worktreesDir(null), "~/.herdr/worktrees");
  assert.equal(worktreesDir("{}"), "~/.herdr/worktrees");
  assert.equal(worktreesDir(JSON.stringify({ worktrees: { directory: "/srv/wt/" } })), "/srv/wt");
  assert.equal(worktreesDir(JSON.stringify({ worktrees: { directory: "~/wt" } })), "~/wt");
  assert.throws(() => worktreesDir(JSON.stringify({ worktrees: { directory: "wt" } })), /absolute path or start with ~\//);
  assert.throws(() => worktreesDir(JSON.stringify({ worktrees: { directory: " " } })), /non-empty/);
});

test("names: a repo after its main checkout or its bare folder's project; a branch's folder as the shipped mod names it", () => {
  assert.equal(repoName("/home/u/r/app/.git"), "app");
  assert.equal(repoName("/home/u/r/proj/.bare"), "proj");
  assert.equal(repoName("/srv/git/app.git"), "app.git");
  assert.equal(slug("feat/login fix"), "feat-login-fix");
  assert.equal(slug("--x--"), "x");
  assert.match(slug("///"), /^branch-[0-9a-f]{8}$/);
  assert.notEqual(slug("///"), slug("***"));
});

test("CREATE makes a new branch from the folder's HEAD, or checks out one that exists, in <dir>/<repo>/<slug>, ~ being the home", async () => {
  const main = repo();
  git(join(home, "wt/a"), "commit", "-q", "--allow-empty", "-m", "on a");
  const head = git(join(home, "wt/a"), "rev-parse", "HEAD");
  const made = await sh(CREATE, join(home, "wt/a/sub"), null, ["~/made", "fix/login", "fix-login"]);
  assert.equal(made.code, 0, made.stderr);
  const path = join(home, "made/repo/fix-login");
  assert.equal(made.stdout.trim().split("\n").at(-1), path);
  assert.equal(git(path, "rev-parse", "--abbrev-ref", "HEAD"), "fix/login");
  assert.equal(git(path, "rev-parse", "HEAD"), head, "starts from the folder's HEAD");
  git(main, "branch", "old");
  const old = await sh(CREATE, main, null, [join(home, "abs"), "old", "old"]);
  assert.equal(old.code, 0, old.stderr);
  assert.equal(git(join(home, "abs/repo/old"), "rev-parse", "--abbrev-ref", "HEAD"), "old");
  // A branch already checked out elsewhere: git refuses, and says why.
  const again = await sh(CREATE, main, null, [join(home, "abs"), "feat/a", "feat-a"]);
  assert.notEqual(again.code, 0);
  assert.match(again.stderr, /feat\/a/);
});

test("CREATE names a bare repo kept as <project>/.bare after the project", async () => {
  fresh();
  const seed = join(home, "seed");
  mkdirSync(seed);
  git(seed, "init", "-q");
  commit(seed, "a");
  git(home, "clone", "-q", "--bare", seed, join(home, "proj/.bare"));
  git(join(home, "proj/.bare"), "worktree", "add", "-q", join(home, "proj/master"), "master");
  const r = await sh(CREATE, join(home, "proj/master"), null, [join(home, "wt"), "b", "b"]);
  assert.equal(r.code, 0, r.stderr);
  assert.equal(r.stdout.trim().split("\n").at(-1), join(home, "wt/proj/b"));
});

test("a rejected list: the time limit, a missing folder, another machine away, else exec's words with no hint", () => {
  assert.deepEqual(probeFailure(new Error("x"), 15000, "nexus", true), { hint: "took over 15 s", sub: null });
  assert.deepEqual(probeFailure(new Error("Operation timed out"), 10, "nexus", true), { hint: "nexus is away", sub: "Operation timed out" });
  assert.deepEqual(probeFailure(new Error("unreachable"), 10, "nexus", false), { hint: "", sub: "unreachable" });
  assert.deepEqual(probeFailure(new Error("sh: not found"), 10, null, true), { hint: "", sub: "sh: not found" }, "never away here");
  assert.deepEqual(probeFailure(new Error("no such folder: /w"), 10, null, false), { hint: "folder gone", sub: "no such folder: /w" });
});

test("the current checkout is found when git and the agent spell macOS's /tmp differently", () => {
  const wt = parseWorktrees(["git=yes", "top=/tmp/x", "--list--", "worktree /private/tmp/x", "HEAD abc", "detached", "", "--refs--", ""].join("\n"));
  assert.equal(wt.list[0].current, true);
});
