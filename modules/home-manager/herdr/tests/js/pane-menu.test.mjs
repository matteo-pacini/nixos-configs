import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mock } from "herdr";
import { find } from "gpui-kit";
import PaneMenu from "../../mods/pane-menu/main.js";

// Herdr opens the terminal menu at mod.json's overlay size, and a popup is
// only as tall as its items up to that height: past it, the last items are
// cut off. So the height has to hold the longest menu the mod draws.
const { overlay } = JSON.parse(readFileSync(new URL("../../mods/pane-menu/mod.json", import.meta.url), "utf8"));

// As space-tree's menuHeight: 31 an item, the popup's padding, 9 a line.
const ROW = 31;

// The items `render()` draws for a right-click on `terminal`'s pane, as
// [{ sep }] in order.
function items(terms, appOf) {
  mock({
    terminals: () => terms,
    panes: () => terms.map((t) => ({ pane: `p_${t.address}`, terminal: t.address, app: appOf(t), program: { agent: Boolean(appOf(t)) }, status: "idle" })),
    keys: () => [],
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    props: () => ({ tab: "pane", target: { pane: "p_t6", terminal: "t6" }, overlay: "ov" }),
  });
  const view = new PaneMenu();
  view.init({}, { focus_handle: () => ({ focus() {} }), spawn() {}, notify() {} });
  const tree = view.render({});
  const out = [];
  for (let i = 0; find(tree, `pm-${i}`); i++) out.push(view.items()[i]);
  return out;
}

const height = (list) => list.length * ROW + 10 + 9 * list.filter((it, i) => it.sep && i > 0).length;

test("the longest menu fits: a Claude Code sub-agent's pane, with Send back, Quit and Close pane", () => {
  const terms = [
    { address: "t1", state: "live", labels: {} },
    { address: "t6", parent: "t1", name: "helper", state: "live", labels: {} },
  ];
  const list = items(terms, () => "claude-code");
  assert.deepEqual(list.map((it) => it.label),
    ["Rename", "Copy herdr context", "Split right", "Split down", "Zoom", "Send right-clicks to pane", "Send back to t1", "Quit", "Close pane"]);
  assert.ok(height(list) <= overlay.height, `${height(list)} px of items in a ${overlay.height} px popup`);
});

test("a plain shell's menu fits too", () => {
  const list = items([{ address: "t6", state: "live", labels: {} }], () => null);
  assert.ok(height(list) <= overlay.height);
});
