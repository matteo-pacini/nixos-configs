import { test } from "node:test";
import assert from "node:assert/strict";
import { DIR, WORKTREE, paneCwd, livePlace, place, placeKey, badge, elsewhere } from "../../lib/place.js";

// Where a space is and where each of its panes works (lib/place.js).

const space = { id: "s1", folder: "/home/u/made", tabs: [{ id: "a" }, { id: "b" }] };
const pane = (tab, cwd, extra = {}) => ({ pane: `p-${tab}-${cwd}`, terminal: `t-${tab}`, tab, cwd, app: null, ...extra });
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

test("livePlace: the first pane in the space's tabs with a folder", () => {
  const ps = [pane("other", "/elsewhere"), pane("a", null), pane("b", "/second")];
  assert.equal(livePlace(space, ps), "/second");
});

test("livePlace: a Claude pane's reported folder, through its terminal's labels", () => {
  const ps = [pane("a", "/start", { app: "claude-code" })];
  const labelsOf = (t) => (t === "t-a" ? { [DIR]: "/moved" } : null);
  assert.equal(livePlace(space, ps, labelsOf), "/moved");
});

test("livePlace: the folder it was made in when no pane says, null without one", () => {
  assert.equal(livePlace(space, [pane("other", "/x")]), "/home/u/made");
  assert.equal(livePlace({ ...space, folder: null }, []), null);
});

test("place: a pinned home wins over the live rule", () => {
  const ps = [pane("a", "/live")];
  assert.equal(place(space, ps, { s1: "/pinned" }), "/pinned");
  assert.equal(place(space, ps, { other: "/pinned" }), "/live");
  assert.equal(place(space, ps, undefined), "/live");
});

test("place: a pinned home that is gone falls back to the live rule", () => {
  const ps = [pane("a", "/live")];
  const gone = (f) => f === "/pinned";
  assert.equal(place(space, ps, { s1: "/pinned" }, gone), "/live");
});

test("place: the live rule reads labels through labelsOf", () => {
  const ps = [pane("a", "/start", { app: "claude-code" })];
  assert.equal(place(space, ps, {}, () => false, () => ({ [DIR]: "/moved" })), "/moved");
});

test("placeKey: [machine, folder], this computer as null", () => {
  assert.equal(placeKey(undefined, "/x"), JSON.stringify([null, "/x"]));
  assert.equal(placeKey("nexus", "/x"), JSON.stringify(["nexus", "/x"]));
});

test("badge: no label outside git", () => {
  assert.equal(badge(null, git("nixos", "/r/nixos")), null);
});

test("badge: same while the space's git is unknown, and in its own checkout", () => {
  const g = git("nixos", "/r/nixos", "feat/a", { ahead: 2, behind: 1 });
  assert.deepEqual(badge(g, undefined), { kind: "same", repo: "nixos", branch: "feat/a", sha: "0123456", ahead: 2, behind: 1 });
  assert.equal(badge(g, git("nixos", "/r/nixos")).kind, "same");
});

test("badge: another checkout of the repo is a worktree; another repo, or a space outside git, is repo", () => {
  const g = git("nixos", "/wt/feat-a", "feat/a");
  assert.equal(badge(g, git("nixos", "/r/nixos")).kind, "worktree");
  assert.equal(badge(g, git("herdr", "/r/herdr")).kind, "repo");
  assert.equal(badge(g, null).kind, "repo");
});

test("badge: detached has no branch and the short commit; no commit yet has no sha", () => {
  assert.deepEqual([badge(git("n", "/n", null), undefined).branch, badge(git("n", "/n", null), undefined).sha], [null, "0123456"]);
  assert.equal(badge(git("n", "/n", "master", { oid: null }), undefined).sha, null);
});

test("elsewhere: each other checkout once, in order, leaving out the space's own and folders outside git", () => {
  const a = git("nixos", "/r/nixos");
  const wt = git("nixos", "/wt/peek", "feat/peek");
  const herdr = git("herdr", "/r/herdr", "fix-x");
  const out = elsewhere(a, [a, git("nixos", "/r/nixos"), herdr, null, wt, git("herdr", "/r/herdr", "fix-x")]);
  assert.deepEqual(out.map((b) => [b.kind, b.repo, b.branch]), [["repo", "herdr", "fix-x"], ["worktree", "nixos", "feat/peek"]]);
});

test("elsewhere: a space outside git has every pane's checkout as another repo", () => {
  const out = elsewhere(null, [git("nixos", "/r/nixos"), null]);
  assert.deepEqual(out.map((b) => b.kind), ["repo"]);
  assert.deepEqual(elsewhere(null, []), []);
});
