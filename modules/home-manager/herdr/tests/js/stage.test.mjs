import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { allShown, keepAlone, onScreen, show, showAll, showSpace, shownIn } from "../../lib/stage.js";

// Herdr with two spaces: `work` has t1 (an agent with sub-agent t9 under it)
// and t2 in tabs of their own, `split` has t3 and t4 side by side and a
// viewer pane. Commands change it as Herdr does.
function herdr() {
  const w = {
    child: "main", tab: "a", focus: "p1", shown: {}, store: {},
    tabs: { work: ["a", "b"], split: ["c"] },
    panes: [["p1", "t1", "a"], ["p2", "t2", "b"], ["p3", "t3", "c"], ["p4", "t4", "c"], ["p5", null, "c"]].map(([pane, terminal, tab]) => ({ pane, terminal, tab, zoomed: false })),
    terms: [{ address: "t1" }, { address: "t2" }, { address: "t3" }, { address: "t4" }, { address: "t8", parent: "t1" }, { address: "t9", parent: "t8" }].map((k) => ({ state: "live", ...k })),
  };
  const spaceOf = (tab) => Object.keys(w.tabs).find((s) => w.tabs[s].includes(tab));
  const last = { work: "a", split: "c" };
  mock({
    layout: () => ({ id: "root", children: [{ id: "stage", active: w.child }] }),
    spaces: () => Object.entries(w.tabs).map(([id, tabs]) => ({ id, active: id === spaceOf(w.tab), tabs: tabs.map((t) => ({ id: t, active: t === (id === spaceOf(w.tab) ? w.tab : last[id]) })) })),
    panes: () => w.panes.map((p) => ({ ...p, focused: p.pane === w.focus })),
    terminals: () => w.terms,
    focused: () => (w.focus ? { pane: w.focus, terminal: w.panes.find((p) => p.pane === w.focus).terminal, shown: w.shown[w.focus] ?? null } : null),
    shared: (k) => w.store[k],
    setShared: (k, v) => (w.store[k] = v),
    run: (name, a) => {
      if (name === "layout.select") w.child = a.child;
      if (name === "pane.focus") { w.focus = a.pane; w.tab = w.panes.find((p) => p.pane === a.pane).tab; last[spaceOf(w.tab)] = w.tab; }
      if (name === "pane.zoom") w.panes.find((p) => p.pane === a.pane).zoomed = true;
      if (name === "terminal.show") w.shown[a.pane] = a.terminal;
      if (name === "space.select") { w.tab = last[a.id]; w.focus = w.panes.find((p) => p.tab === w.tab).pane; }
    },
  });
  return w;
}
const ran = () => calls.filter(([n]) => n === "run").map(([, name, args]) => [name, args]);

test("show puts one terminal on screen with the keyboard", () => {
  herdr();
  assert.equal(onScreen(), "t1");
  assert.equal(show("t2"), true);
  assert.deepEqual(ran(), [["pane.focus", { pane: "p2" }]]);
  assert.equal(onScreen(), "t2");
});

test("a sub-agent, however deep, shows in the pane of its nearest ancestor with one; that ancestor's click puts it back", () => {
  const w = herdr();
  show("t9");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p1" }], ["terminal.show", { terminal: "t9", pane: "p1" }]]);
  assert.equal(onScreen(), "t9");
  assert.equal(shownIn("p1"), "t9");
  // A dialog takes the keyboard: it is still what is on screen.
  w.focus = null;
  assert.equal(onScreen(), "t9");
  w.focus = "p1";
  calls.length = 0;
  show("t1");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p1" }], ["terminal.show", { pane: "p1" }]]);
  assert.equal(onScreen(), "t1");
});

test("a shown sub-agent that ends leaves its ancestor on screen", () => {
  const w = herdr();
  show("t9");
  assert.equal(onScreen(), "t9");
  w.terms.find((k) => k.address === "t9").state = "finished";
  w.focus = null;
  assert.equal(onScreen(), "t1");
});

test("a terminal nothing can show is refused, and changes nothing", () => {
  const w = herdr();
  w.terms.push({ address: "t20", state: "live", parent: "t21" }, { address: "t21", state: "live", parent: "t20" });
  assert.equal(show("gone"), false);
  assert.equal(show("t20"), false, "parents that go round in a circle");
  assert.deepEqual(ran(), []);
});

test("a tab split elsewhere shows one of its terminals, whichever way it comes on screen", () => {
  let w = herdr();
  show("t4");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p4" }], ["pane.zoom", { pane: "p4" }]]);
  assert.equal(onScreen(), "t4");
  w = herdr();
  showSpace("split");
  assert.deepEqual(ran(), [["space.select", { id: "split" }], ["pane.zoom", { pane: "p3" }]]);
  w = herdr();
  w.tab = "c"; w.focus = "p4";
  keepAlone();
  keepAlone();
  assert.deepEqual(ran(), [["pane.zoom", { pane: "p4" }]], "once: it is alone then");
});

test("one terminal beside a viewer is no split", () => {
  const w = herdr();
  w.panes = w.panes.filter((p) => p.pane !== "p4");
  show("t3");
  assert.deepEqual(ran(), [["pane.focus", { pane: "p3" }]]);
});

test("Show all: cards in place of the terminal, for that space; a terminal shown puts them away", () => {
  herdr();
  assert.equal(allShown(), null);
  showAll("split");
  assert.equal(allShown(), "split");
  assert.equal(onScreen(), null);
  calls.length = 0;
  keepAlone();
  assert.deepEqual(ran(), [], "nothing is on screen to keep alone");
  show("t2");
  assert.deepEqual(ran()[0], ["layout.select", { stack: "stage", child: "main" }]);
  assert.deepEqual([allShown(), onScreen()], [null, "t2"]);
});
