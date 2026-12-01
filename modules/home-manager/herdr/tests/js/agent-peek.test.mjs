import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { find } from "gpui-kit";
import AgentPeek from "../../mods/agent-peek/main.js";

// The sub-agent peek window's bar: its switch and buttons, and what they ask
// herdr for.

const NOW_S = Math.floor(Date.now() / 1000);
const kid = (labels = {}, extra = {}) => ({ address: "t9", parent: "t1", report: { app: "claude-code" }, state: "live", name: "explore",
  labels: { "agent.cache_ttl": "1h", "agent.cache_until": String(NOW_S + 40 * 60), ...labels }, ...extra });

function start({ term = kid(), terms = [], panes = [] } = {}) {
  mock({
    agents: () => [],
    terminals: () => [{ address: "t1", name: "lead", state: "live", labels: {} }, term, ...terms],
    panes: () => panes,
    props: () => ({ terminal: "t9", overlay: "o1" }),
    theme: () => new Proxy({}, { get: (_t, k) => `t.${String(k)}` }),
    run: () => {},
    closeOverlay: () => null,
    hc: async () => ({ code: 0, stdout: "", stderr: "" }),
  });
  let every = null;
  const cx = { timer: { every: (ms, fn) => { every = ms; } }, notify() {}, stop_propagation() { cx.stopped = true; } };
  const view = new AgentPeek();
  view.init({}, cx);
  return { view, cx, every };
}
const text = (el) => (el.kids ?? []).filter((c) => typeof c === "string").join("");
const asked = () => calls.filter(([n]) => n === "run" || n === "closeOverlay" || n === "hc").map(([n, ...a]) => [n, ...a]);

test("a Claude Code sub-agent's bar has the switch, '+N' and all", () => {
  const { view, cx } = start({ term: kid({ "agent.keep_warm": "1" }),
    terms: [{ address: "t10", parent: "t9", report: { app: "claude-code" }, state: "live", labels: { "agent.keep_warm": "1" } }] });
  const sw = find(view.render(cx), "peek-warm");
  assert.ok(sw);
  assert.match(text(sw), /^Warm · \d+m · \+1$/);
});

test("no switch on a sub-agent that isn't Claude Code", () => {
  const { view, cx } = start({ term: { address: "t9", parent: "t1", report: { app: "opencode" }, state: "live", labels: { "agent.cache_ttl": "1h" } } });
  assert.equal(find(view.render(cx), "peek-warm"), null);
});

test("the switch toggles the branch without a drag", async () => {
  const { view, cx } = start();
  const sw = find(view.render(cx), "peek-warm");
  cx.stopped = false;
  sw.on.on_mouse_down_left({}, cx);
  assert.equal(cx.stopped, true, "its press doesn't move the window");
  calls.length = 0;
  sw.on.on_click({}, cx);
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(asked(), [["hc", ["label", "t9", "agent.keep_warm=1"]]]);
});

test("every button stops its press", () => {
  const { view, cx } = start();
  for (const id of ["keep", "close"]) {
    cx.stopped = false;
    find(view.render(cx), id).on.on_mouse_down_left({}, cx);
    assert.equal(cx.stopped, true, id);
  }
});

test("↗ go to closes the window before it focuses the agent's pane", () => {
  const { view, cx } = start({ panes: [{ pane: "p7", terminal: "t9" }] });
  const b = find(view.render(cx), "keep");
  assert.equal(text(b), "↗ go to");
  calls.length = 0;
  b.on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"], ["run", "pane.focus", { pane: "p7" }]]);
});

test("↗ keep gives a pane-less agent a tab; ✕ closes", () => {
  const { view, cx } = start();
  calls.length = 0;
  find(view.render(cx), "keep").on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"], ["run", "terminal.keep", { terminal: "t9" }]]);
  calls.length = 0;
  find(view.render(cx), "close").on.on_click({}, cx);
  assert.deepEqual(asked(), [["closeOverlay", "o1"]]);
});

test("the bar redraws every 30 s for the countdown", () => {
  assert.equal(start().every, 30000);
});
