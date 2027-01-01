import { test } from "node:test";
import assert from "node:assert/strict";
import { folders, lastFolder, listed } from "../../lib/folders.js";
import { tail } from "../../lib/tail.js";

const H = "/home/u";
const space = { id: "s", tabs: [{ id: "a" }, { id: "b", active: true }, { id: "c" }] };
const pane = (terminal, tab, cwd, extra = {}) => ({ pane: `p-${terminal}`, terminal, tab, cwd, app: null, ...extra });
const none = () => null;

test("lastFolder: the terminal last on screen, Claude Code where it says it works", () => {
  const ps = [pane("t1", "a", "/one"), pane("t2", "b", "/two")];
  assert.equal(lastFolder(space, ps, none), "/two");
  assert.equal(lastFolder(space, [{ ...ps[1], app: "claude-code" }], () => ({ "agent.dir": "/work" })), "/work");
  // Of a split, the one that was alone on screen.
  assert.equal(lastFolder(space, [ps[1], pane("t3", "b", "/three", { zoomed: true })], none), "/three");
  assert.equal(lastFolder(space, [ps[0]], none), "/one", "nothing in the shown tab");
  assert.equal(lastFolder(space, [pane("t9", "other", "/x")], none), null);
});

test("folders: each once with its count, the last one on screen first, then the busiest", () => {
  const ps = [pane("t1", "a", "/one"), pane("t2", "b", "/two"), pane("t3", "c", "/three"), pane("t4", "c", "/three"), pane("t9", "other", "/x")];
  assert.deepEqual(folders(space, ps, none), [{ path: "/two", count: 1 }, { path: "/three", count: 2 }, { path: "/one", count: 1 }]);
});

const here = [{ path: `${H}/r/web`, count: 2 }, { path: `${H}/r/app`, count: 1 }];
const names = (typed, recent = [`${H}/r/app`, `${H}/notes`, `${H}/web-old`]) => listed({ here, recent, typed }).map((g) => [g.name, g.rows.map((r) => r.name)]);

test("listed: the space's folders, then the recent ones it doesn't have", () => {
  assert.deepEqual(names(""), [["In this space", ["~/r/web", "~/r/app"]], ["Recent", ["~/notes", "~/web-old"]]]);
  assert.equal(listed({ here, recent: [], typed: "" })[0].rows[0].hint, "2 terminals");
});

test("listed: what is typed filters both; a path not listed comes first, as typed", () => {
  assert.deepEqual(names("WEB"), [["In this space", ["~/r/web"]], ["Recent", ["~/web-old"]]]);
  assert.deepEqual(names("~/r/w"), [["This path", ["~/r/w"]], ["In this space", ["~/r/web"]]]);
  assert.deepEqual(names("~/r/web"), [["In this space", ["~/r/web"]]], "listed already");
  assert.deepEqual(names("nothing"), []);
});

test("tail: the last lines that say something", () => {
  assert.deepEqual(tail("one\n\ntwo  \nthree\n\n", 2, false), ["two", "three"]);
  assert.deepEqual(tail("", 2, false), []);
});

test("tail: Claude Code's prompt and status line are left out", () => {
  const rule = "─".repeat(40);
  const screen = ["● Wrote the tests.", "", "✻ Baked for 12s", "", rule, "❯ ", rule, "  Opus 5.6  Ctx: 12%", ""].join("\n");
  assert.deepEqual(tail(screen, 2, true), ["● Wrote the tests.", "✻ Baked for 12s"]);
  assert.deepEqual(tail(screen, 1, false), ["  Opus 5.6  Ctx: 12%"]);
});
