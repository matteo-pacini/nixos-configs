import { test } from "node:test";
import assert from "node:assert/strict";
import { DIR, WORKTREE, paneCwd, placeKey, badge, folderName, shortFolder } from "../../lib/place.js";

// Where each pane works, and how its rows and labels name that (lib/place.js).

const git = (repo, top, branch = "master", extra = {}) =>
  ({ name: repo, repo: JSON.stringify([null, `/r/${repo}/.git`]), top, branch, oid: "0123456789abcdef", ahead: 0, behind: 0, ...extra });

test("paneCwd: Claude Code's reported folder, then its worktree, then the live folder", () => {
  const claude = { app: "claude-code", cwd: "/start" };
  assert.equal(paneCwd(claude, { [DIR]: "/moved", [WORKTREE]: "/wt" }), "/moved");
  assert.equal(paneCwd(claude, { [WORKTREE]: "/wt" }), "/wt");
  assert.equal(paneCwd(claude, {}), "/start");
  assert.equal(paneCwd(claude, null), "/start");
});

test("paneCwd: anything else is its live folder, labels or not; null when nothing says", () => {
  assert.equal(paneCwd({ app: "codex", cwd: "/live" }, { [DIR]: "/moved" }), "/live");
  assert.equal(paneCwd({ app: null, cwd: null }, null), null);
  assert.equal(paneCwd(undefined, null), null);
});

test("placeKey: [machine, folder], this computer as null", () => {
  assert.equal(placeKey(undefined, "/x"), JSON.stringify([null, "/x"]));
  assert.equal(placeKey("nexus", "/x"), JSON.stringify(["nexus", "/x"]));
});

test("badge: no label outside git", () => {
  assert.equal(badge(null), null);
});

test("badge: a main checkout is quiet on master/main only", () => {
  const g = git("nixos", "/r/nixos", "feat/a", { ahead: 2, behind: 1 });
  assert.deepEqual(badge(g), { kind: "main", quiet: false, repo: "nixos", branch: "feat/a", sha: "0123456", ahead: 2, behind: 1 });
  assert.equal(badge(git("nixos", "/r/nixos", "master")).quiet, true);
  assert.equal(badge(git("nixos", "/r/nixos", "main")).quiet, true);
});

test("badge: a linked worktree, never quiet, whatever its branch", () => {
  const b = badge(git("nixos", "/wt/main", "main", { linked: true }));
  assert.deepEqual([b.kind, b.quiet], ["worktree", false]);
});

test("badge: detached has no branch and the short commit; no commit yet has no sha", () => {
  assert.deepEqual([badge(git("n", "/n", null)).branch, badge(git("n", "/n", null)).sha], [null, "0123456"]);
  assert.equal(badge(git("n", "/n", "master", { oid: null })).sha, null);
});

test("folderName: in a repo, its name and the path within the checkout", () => {
  const g = git("nixos-configs", "/home/u/r/nixos-configs");
  assert.equal(folderName("/home/u/r/nixos-configs", g), "nixos-configs");
  assert.equal(folderName("/home/u/r/nixos-configs/modules/herdr/", g), "nixos-configs/modules/herdr");
  // A worktree is named by its repo, not its own folder.
  assert.equal(folderName("/h/.herdr/worktrees/x/src", git("nixos-configs", "/h/.herdr/worktrees/x")), "nixos-configs/src");
});

test("folderName: outside git, the path from its home on Linux, macOS or root; else whole; null for none", () => {
  assert.equal(folderName("/home/u", null), "~");
  assert.equal(folderName("/home/u/notes", null), "~/notes");
  assert.equal(folderName("/Users/u/notes", null), "~/notes");
  assert.equal(folderName("/root/x", null), "~/x");
  assert.equal(folderName("/mnt/games", null), "/mnt/games");
  assert.equal(folderName("/home/user2x", git("r", "/elsewhere")), "~");
  assert.equal(folderName(null, null), null);
});

test("shortFolder: inner folders give way first, then the end is cut", () => {
  assert.equal(shortFolder("nixos-configs/herdr", 34), "nixos-configs/herdr");
  assert.equal(shortFolder("nixos-configs/modules/home-manager/herdr/tests/js", 34), "nixos-configs/…/js");
  assert.equal(shortFolder("a-very-long-repository-name-indeed/x/y", 20), "a-very-long-reposit…");
  assert.equal(shortFolder(null, 10), null);
});
