import { test } from "node:test";
import assert from "node:assert/strict";
import { top, moved, moves, drop, accepts, next } from "../../lib/tree.js";

test("top: blocked over done over working over idle", () => {
  assert.equal(top(["idle", "working", "done"]), "done");
  assert.equal(top(["working", "blocked", "done"]), "blocked");
  assert.equal(top([null, "idle"]), "idle");
  assert.equal(top([]), null);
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

test("drop: a space dragged down lands after its target, up before it", () => {
  const ids = ["a", "b", "c", "d"];
  assert.deepEqual(apply(ids, drop(ids, "a", "c", 0)), ["b", "c", "a", "d"]);
  assert.deepEqual(apply(ids, drop(ids, "d", "b", 0)), ["a", "d", "b", "c"]);
});

test("drop: indexes count from the machine's first space", () => {
  assert.deepEqual(drop(["x", "y"], "y", "x", 3), [{ id: "y", index: 4 }]);
});

test("accepts: spaces among their own machine's spaces, not onto themselves", () => {
  assert.equal(accepts({ machine: null, id: "a" }, { machine: null, id: "b" }), true);
  assert.equal(accepts({ machine: null, id: "a" }, { machine: "nexus", id: "b" }), false);
  assert.equal(accepts({ machine: "nexus", id: "a" }, { machine: "nexus", id: "a" }), false);
});

test("next: the one after the focused one, round again, the first with none focused", () => {
  const list = [{ id: 1 }, { id: 2, focused: true }, { id: 3 }];
  assert.equal(next(list).id, 3);
  assert.equal(next([{ id: 1 }, { id: 2 }, { id: 3, focused: true }]).id, 1);
  assert.equal(next([{ id: 1 }, { id: 2 }]).id, 1);
  assert.equal(next([]), null);
});
