import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import SpaceMenu from "../../mods/space-menu/main.js";

// The space menu: a space is a category tied to no folder, so it renames and
// closes it, and nothing that acts on a checkout.

const space = { id: "s1", name: "work", machine: null, folder: "/home/u/made", tabs: [{ id: "tab-1" }] };

function start() {
  mock({
    spaces: () => [space],
    keys: () => [{ section: "global", action: "space.rename", keys: "shift-f2" }],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ tab: "space", target: { id: "s1" }, overlay: "o1" }),
    closeOverlay: () => {},
    run: () => {},
  });
  const cx = { focus_handle: () => ({ focus() {} }), spawn() {}, notify() {} };
  const view = new SpaceMenu();
  view.init({}, cx);
  return view;
}

// Clicks the item labelled `label`.
function choose(view, label) {
  const i = view.items().findIndex((it) => it.label === label);
  assert.ok(i >= 0, `${label} is listed`);
  calls.length = 0;
  find(view.render(), `sm-${i}`).on.on_click();
}

test("Rename and Close only, with the keys bound to them", () => {
  const view = start();
  assert.deepEqual(view.items().map((it) => [it.label, it.hint]), [["Rename", "shift-f2"], ["Close", ""]]);
});

test("each runs its command on this space", () => {
  const view = start();
  choose(view, "Rename");
  assert.deepEqual(calls.filter((c) => c[0] === "run").map((c) => c.slice(1)), [["space.rename", { id: "s1" }]]);
  choose(view, "Close");
  assert.deepEqual(calls.filter((c) => c[0] === "run").map((c) => c.slice(1)), [["space.close", { id: "s1" }]]);
});
