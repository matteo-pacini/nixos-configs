// What is on screen: one terminal, or Show all's cards (mods/overview). The
// layout's `stage` stack holds both. Every mod that puts a terminal on screen
// goes through show(), so there is never more than one.

import { focused, layout, panes, run, setShared, shared, spaces, terminals } from "herdr";
import { find } from "./ui.js";

const ALL = "stage.all";
const STAGE = "stage", TERMINAL = "main", CARDS = "overview";

const child = () => find(layout(), STAGE)?.active;
const pick = (to) => {
  if (child() !== to) run("layout.select", { stack: STAGE, child: to });
};

const activeTab = (s) => s?.tabs?.find((c) => c.active);
// A pane without a terminal is a mod's (a viewer): it may share the screen.
const paneIn = (tab) => {
  const ps = panes().filter((p) => p.tab === tab && p.terminal);
  return ps.find((p) => p.zoomed) ?? ps.find((p) => p.focused) ?? ps[0] ?? null;
};

// A split made elsewhere (Herdr's own commands, another screen) is zoomed to
// one of its panes. Zoom follows the focus from then on.
const zoom = (pane) => {
  const ps = panes().filter((p) => p.tab === pane?.tab && p.terminal);
  if (ps.length > 1 && !ps.some((p) => p.zoomed)) run("pane.zoom", { pane: pane.pane });
};

// The sub-agent shown in its ancestor's pane, { pane, terminal }, or null.
// focused() says so only while that pane has the keyboard, which a dialog
// takes, so the last answer is kept.
let inPlace = null;

/** The address of the terminal on screen: a sub-agent's while it is shown in
 *  place of the terminal whose pane that is. Null while Show all is up, or
 *  when no terminal is open. */
export function onScreen() {
  if (child() === CARDS) return null;
  const p = paneIn(activeTab(spaces().find((s) => s.active))?.id);
  if (!p) return null;
  const f = focused();
  if (f?.pane === p.pane) inPlace = f.shown ? { pane: p.pane, terminal: f.shown } : null;
  return inPlace?.pane === p.pane && terminals().some((k) => k.address === inPlace.terminal && k.state === "live") ? inPlace.terminal : p.terminal;
}

/** The sub-agent shown in pane `pane` as onScreen() last found it, or null. */
export const shownIn = (pane) => (inPlace?.pane === pane ? inPlace.terminal : null);

/** The id of the space Show all is showing; null while a terminal is. */
export const allShown = () => (child() === CARDS ? shared(ALL) ?? null : null);

/** Shows the terminal at `address`, alone, with the keyboard. One without a
 *  pane, a sub-agent, is shown in the pane of its nearest ancestor that has
 *  one, until another terminal is shown. False when nothing can show it. */
export function show(address) {
  const terms = terminals(), ps = panes();
  let at = address, p = null;
  for (const seen = new Set(); at && !seen.has(at); at = terms.find((k) => k.address === at)?.parent) {
    seen.add(at);
    p = ps.find((x) => x.terminal === at);
    if (p) break;
  }
  if (!p) return false;
  const was = onScreen();
  pick(TERMINAL);
  run("pane.focus", { pane: p.pane });
  zoom(p);
  if (at !== address) run("terminal.show", { terminal: address, pane: p.pane });
  else if (inPlace?.pane === p.pane && was !== address) run("terminal.show", { pane: p.pane });
  return true;
}

/** Shows space `id` where it was left: the terminal last on screen in it. */
export function showSpace(id) {
  pick(TERMINAL);
  run("space.select", { id });
  zoom(paneIn(activeTab(spaces().find((s) => s.id === id))?.id));
}

/** Shows space `id`'s terminals as cards. */
export function showAll(id) {
  setShared(ALL, id);
  run("space.select", { id });
  pick(CARDS);
}

/** Zooms the terminal on screen when a split has put another beside it. */
export function keepAlone() {
  if (child() !== CARDS) zoom(paneIn(activeTab(spaces().find((s) => s.active))?.id));
}
