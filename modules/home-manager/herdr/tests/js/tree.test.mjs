import { test } from "node:test";
import assert from "node:assert/strict";
import { top, folders, label, moved, moves, drop, accepts, next } from "../../lib/tree.js";

const repo = (name, machine = null) => JSON.stringify([machine, `/r/${name}/.git`]);
// A row: space `id`, in `name`'s repo on `branch` (a linked worktree when
// `linked`), or outside git when `name` is null.
const row = (id, name, branch = "master", linked = false, extra = {}) => ({
  w: { id, name: extra.space ?? name ?? id, named: Boolean(extra.space), machine: extra.machine ?? null },
  g: name ? { name, branch, linked, repo: repo(name, extra.machine ?? null) } : null,
});
const shape = (fs) => fs.map((f) => [f.repo, f.single, f.rows.map((r) => r.w.id)]);

test("top: blocked over done over working over idle", () => {
  assert.equal(top(["idle", "working", "done"]), "done");
  assert.equal(top(["working", "blocked", "done"]), "blocked");
  assert.equal(top([null, "idle"]), "idle");
  assert.equal(top([]), null);
});

test("folders: one per repo, in the order of their first space", () => {
  const fs = folders([row("a", "nixos"), row("b", "solar"), row("c", "nixos", "feat/x", true)]);
  assert.deepEqual(shape(fs), [["nixos", false, ["a", "c"]], ["solar", true, ["b"]]]);
});

test("folders: the main checkout leads its worktrees, whatever the spaces' order", () => {
  const fs = folders([row("w1", "nixos", "feat/x", true), row("m", "nixos"), row("w2", "nixos", "feat/y", true)]);
  assert.deepEqual(shape(fs), [["nixos", false, ["m", "w1", "w2"]]]);
});

test("folders: spaces outside git are never grouped", () => {
  const fs = folders([row("a", null), row("b", null)]);
  assert.deepEqual(shape(fs), [[null, true, ["a"]], [null, true, ["b"]]]);
});

test("folders: the same repo on two machines is two folders", () => {
  const fs = folders([row("a", "nixos"), row("b", "nixos", "master", false, { machine: "nexus" })]);
  assert.deepEqual(fs.map((f) => [f.machine, f.single]), [[null, true], ["nexus", true]]);
});

test("folders: two spaces on one checkout are two rows of one folder", () => {
  assert.deepEqual(shape(folders([row("a", "nixos"), row("b", "nixos")])), [["nixos", false, ["a", "b"]]]);
});

test("folders: worktrees without their main checkout still share a folder", () => {
  const fs = folders([row("w1", "nixpkgs", "a", true), row("w2", "nixpkgs", "b", true)]);
  assert.deepEqual(shape(fs), [["nixpkgs", false, ["w1", "w2"]]]);
});

test("label: the main checkout on master/main is quiet", () => {
  assert.deepEqual(label(row("a", "nixos")), { name: null, branch: "master", quiet: true });
  assert.deepEqual(label(row("a", "nixos", "main")), { name: null, branch: "main", quiet: true });
  assert.equal(label(row("a", "nixos", "fix/x")).quiet, false);
  assert.equal(label(row("a", "nixos", "master", true)).quiet, false);
});

test("label: detached has no branch", () => {
  assert.deepEqual(label(row("a", "nixos", null)), { name: null, branch: null, quiet: false });
});

test("label: a name shows only when it says more than the branch and repo", () => {
  assert.equal(label(row("a", "nixos", "feat/e2e", true, { space: "review" })).name, "review");
  assert.equal(label(row("a", "nixos", "feat/e2e", true, { space: "feat-e2e" })).name, null);
  assert.equal(label(row("a", "nixos", "master", false, { space: "NixOS" })).name, null);
  // Not named by anybody: herdr's own name for it.
  assert.equal(label({ w: { id: "a", name: "something", named: false }, g: { name: "nixos", branch: "master", linked: false } }).name, null);
});

test("moved: the item takes the target's place", () => {
  assert.deepEqual(moved(["a", "b", "c", "d"], 0, 2), ["b", "c", "a", "d"]);
  assert.deepEqual(moved(["a", "b", "c", "d"], 3, 1), ["a", "d", "b", "c"]);
});

// What herdr's spaces would be after running `list` on `ids` (index from 1).
function apply(ids, list, offset = 0) {
  const out = [...ids];
  for (const { id, index } of list) out.splice(index - 1 - offset, 0, out.splice(out.indexOf(id), 1)[0]);
  return out;
}

test("moves: nothing when the order already holds", () => {
  assert.deepEqual(moves(["a", "b"], ["a", "b"], 0), []);
});

test("moves: each move counts the ones before it, and lands the wanted order", () => {
  const cur = ["a", "b", "c", "d", "e"], want = ["c", "e", "a", "b", "d"];
  const list = moves(cur, want, 0);
  assert.deepEqual(apply(cur, list), want);
  assert.deepEqual(list[0], { id: "c", index: 1 });
});

test("moves: indexes count from the machine's first space", () => {
  assert.deepEqual(moves(["x", "y"], ["y", "x"], 5), [{ id: "y", index: 6 }]);
});

const nested = () => folders([row("m", "nixos"), row("s", "solar"), row("w1", "nixos", "a", true), row("w2", "nixos", "b", true), row("g", null)]);
const ids = ["m", "s", "w1", "w2", "g"];

test("drop: a folder dragged down lands after its target, its spaces together", () => {
  const fs = nested();
  const list = drop(fs, { kind: "folder", key: fs[0].key }, { kind: "folder", key: fs[2].key }, ids, 0);
  assert.deepEqual(apply(ids, list), ["s", "g", "m", "w1", "w2"]);
});

test("drop: a folder dragged up lands before its target", () => {
  const fs = nested();
  const list = drop(fs, { kind: "folder", key: fs[2].key }, { kind: "folder", key: fs[0].key }, ids, 0);
  assert.deepEqual(apply(ids, list), ["g", "m", "w1", "w2", "s"]);
});

test("drop: a worktree moves within its folder only", () => {
  const fs = nested();
  const list = drop(fs, { kind: "space", key: fs[0].key, id: "w2" }, { kind: "space", key: fs[0].key, id: "w1" }, ids, 0);
  assert.deepEqual(apply(ids, list), ["m", "w2", "w1", "s", "g"]);
});

test("drop: spaces the tree doesn't show yet stay after the rest", () => {
  const fs = nested();
  const all = [...ids, "new"];
  const list = drop(fs, { kind: "folder", key: fs[1].key }, { kind: "folder", key: fs[0].key }, all, 0);
  assert.deepEqual(apply(all, list), ["s", "m", "w1", "w2", "g", "new"]);
});

test("accepts: folders among their machine's folders", () => {
  const f = (key, machine = null) => ({ kind: "folder", key, machine });
  assert.equal(accepts(f("a"), f("b")), true);
  assert.equal(accepts(f("a"), f("a")), false);
  assert.equal(accepts(f("a"), f("b", "nexus")), false);
  assert.equal(accepts(f("a"), { kind: "space", key: "b", id: "x", machine: null }), false);
});

test("accepts: worktrees within their folder, never across the main checkout", () => {
  const s = (id, key = "a", fixed = false) => ({ kind: "space", key, id, machine: null, fixed });
  assert.equal(accepts(s("w1"), s("w2")), true);
  assert.equal(accepts(s("w1"), s("w1")), false);
  assert.equal(accepts(s("w1"), s("w2", "b")), false);
  assert.equal(accepts(s("w1"), s("m", "a", true)), false);
  assert.equal(accepts(s("m", "a", true), s("w1")), false);
});

test("next: the one after the focused one, round again, the first with none focused", () => {
  const list = [{ id: 1 }, { id: 2, focused: true }, { id: 3 }];
  assert.equal(next(list).id, 3);
  assert.equal(next([{ id: 1 }, { id: 2 }, { id: 3, focused: true }]).id, 1);
  assert.equal(next([{ id: 1 }, { id: 2 }]).id, 1);
  assert.equal(next([]), null);
});
