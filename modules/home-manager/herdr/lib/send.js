// Send to space: a terminal moves as it is, still running, into another space
// on this computer, and the terminals under it (its sub-agents, the commands it
// started) go with it. pane-menu's popup picks the space; space-tree's sidebar
// does the move, in a task that outlives the popup.

import { run, panes, spaces, terminals, openOverlay } from "herdr";

/** The shared key pane-menu leaves a move under for space-tree: { terminal, target }. */
export const JOB = "space-tree.send";

/** `address` and every terminal under it (by `parent`), each before the ones under it. */
export function subtree(address, terms) {
  const out = [address];
  for (let i = 0; i < out.length; i++)
    for (const t of terms) if (t.parent === out[i] && !out.includes(t.address)) out.push(t.address);
  return out;
}

/** The space whose tabs hold `tab`. */
export const spaceOf = (list, tab) => list.find((s) => (s.tabs ?? []).some((c) => c.id === tab));

const clip = (name) => (name.length > 14 ? `${name.slice(0, 13)}…` : name);

/**
 * What Send to space offers for terminal `address`: `{ reason }`, the menu
 * item's hint, when it can't move it; else `{ from, targets, moving }`: the
 * space its pane is in, this computer's other spaces in their order, and the
 * panes that go as `{ terminal, pane, tab, name }`, its own first, then those
 * of the terminals under it. A terminal under another goes with that one, never
 * alone; one under it without a pane follows it anyway.
 */
export function sendPlan(address, { terms, panes, spaces }) {
  const term = terms.find((t) => t.address === address);
  const parent = term?.parent && terms.find((t) => t.address === term.parent);
  if (parent) return { reason: `goes with ${clip(parent.name || parent.address)}` };
  if (address.includes("/")) return { reason: "this computer only" };
  const from = spaceOf(spaces, panes.find((p) => p.terminal === address)?.tab);
  if (!from) return { reason: "not in a space" };
  const targets = spaces.filter((s) => !s.machine && s.id !== from.id);
  if (!targets.length) return { reason: "no other space" };
  const moving = subtree(address, terms).flatMap((a) => {
    const p = panes.find((q) => q.terminal === a);
    return p ? [{ terminal: a, pane: p.pane, tab: p.tab, name: p.name ?? null }] : [];
  });
  return { from, targets, moving };
}

/** How many panes space `s` holds. */
export const paneCount = (s, list) => list.filter((p) => spaceOf([s], p.tab)).length;

/**
 * What the popup says before the click when the move empties spaces, which
 * herdr then closes: null when it empties none. A pane already in `target`
 * stays.
 */
export function closingNote(moving, list, all) {
  const going = new Set(moving.map((m) => m.pane));
  const left = all.filter((s) => {
    const mine = list.filter((p) => spaceOf([s], p.tab));
    return mine.length > 0 && mine.every((p) => going.has(p.pane));
  });
  if (!left.length) return null;
  if (left.length > 1) return `${left.slice(0, -1).map((s) => s.name).join(", ")} and ${left.at(-1).name} close: their last terminals go.`;
  const n = paneCount(left[0], list);
  return `${left[0].name} closes: ${n === 1 ? "this is its last terminal" : "these are its last terminals"}.`;
}

/** The popup's height for `plan`: an item a space, and the note under them. */
export const sendHeight = (plan, note) => plan.targets.length * 31 + 10 + (note ? 50 : 0);

/** The menus' Send to space item for terminal `address`: it opens pane-menu's
 *  popup of spaces, or is off saying why. */
export function sendItem(address) {
  const all = { terms: terminals(), panes: panes(), spaces: spaces() };
  const plan = sendPlan(address, all);
  return {
    label: "Send to space",
    icon: "mods/pane-menu/send.svg",
    hint: plan.reason ?? "▸",
    disabled: Boolean(plan.reason),
    act: () => openOverlay({ mod: "pane-menu", kind: "popup", width: 220,
      height: sendHeight(plan, closingNote(plan.moving, all.panes, all.spaces)), props: { send: { terminal: address } } }),
  };
}

/**
 * Moves `plan.moving` into space `target` and shows it there: parks every
 * pane, shows `target`, keeps the terminals back in their old groups (the first
 * of each old tab as a new tab, the rest split right of it), names the panes
 * someone had named and focuses the first. herdr parks and keeps in the
 * background, so each step waits for the last to show (`wait(ms)` sleeps,
 * 3 s at most a step). A terminal that gets no pane there is kept back in its
 * old space, or where herdr shows when that closed. Resolves with the
 * terminals that didn't arrive.
 */
export async function send(plan, target, wait) {
  const paneOf = (t) => panes().find((p) => p.terminal === t);
  const until = async (done) => {
    for (let i = 0; i < 30 && !done(); i++) await wait(100);
    return done();
  };
  const tabs = [...new Set(plan.moving.map((m) => m.tab))];
  const order = tabs.flatMap((tab) => plan.moving.filter((m) => m.tab === tab));
  for (const m of order) run("terminal.park", { terminal: m.terminal });
  await until(() => order.every((m) => !paneOf(m.terminal)));
  run("space.select", { id: target.id });
  await until(() => spaces().find((s) => s.id === target.id)?.active);
  const lost = [];
  for (const [i, m] of order.entries()) {
    const prev = i > 0 && order[i - 1].tab === m.tab ? paneOf(order[i - 1].terminal) : null;
    // A keep to the right splits the focused pane.
    if (prev) run("pane.focus", { pane: prev.pane });
    run("terminal.keep", { terminal: m.terminal, place: prev ? "right" : "tab" });
    if (!(await until(() => paneOf(m.terminal)))) lost.push(m);
    else if (m.name) run("pane.rename", { pane: paneOf(m.terminal).pane, name: m.name });
  }
  if (lost.length) {
    if (spaces().some((s) => s.id === plan.from.id)) run("space.select", { id: plan.from.id });
    for (const m of lost) {
      run("terminal.keep", { terminal: m.terminal, place: "tab" });
      await until(() => paneOf(m.terminal));
    }
  }
  if (paneOf(order[0].terminal)) run("pane.focus", { terminal: order[0].terminal });
  return lost.map((m) => m.terminal);
}
