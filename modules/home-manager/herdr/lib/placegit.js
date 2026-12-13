// The git behind the branch labels pane-header and agent-peek draw. Module
// code is shared by every copy of a mod, so N headers on one place cause one
// git run. No drawing here, so Node tests can load it.

import { terminals, window } from "herdr";
import { gitInfo } from "./git.js";
import { paneCwd, placeKey } from "./place.js";

// How often a place is looked at again while the window is in front: commits
// and pushes from outside a pane's turn move ahead/behind.
const FALLBACK = 30000;

// placeKey() -> { info (undefined until known, null outside git), at, inflight }
const cache = new Map();

/** What git said at `pl` ({ on, cwd }): its lib/git.js info, null outside
 *  git, undefined until known (or `pl` is null). */
export const known = (pl) => (pl ? cache.get(placeKey(pl.on, pl.cwd))?.info : undefined);

/** Looks at git at `pl` ({ on, cwd }), joining a look already running there.
 *  When the machine is away or git can't answer, what was known stays. */
export function look(pl) {
  const k = placeKey(pl.on, pl.cwd);
  let e = cache.get(k);
  if (!e) cache.set(k, (e = { info: undefined, at: 0, inflight: null }));
  if (e.inflight) return e.inflight;
  e.at = Date.now();
  e.inflight = (async () => {
    try {
      const r = await gitInfo(pl.cwd, pl.on);
      if (r.info) e.info = r.info;
      else if (r.none) e.info = null;
    } catch {
      // The machine is away: keep what was shown, look again later.
    } finally {
      e.inflight = null;
    }
  })();
  return e.inflight;
}

/** Forgets every place; for tests. */
export const forget = () => cache.clear();

const labelsOf = (address) => terminals().find((k) => k.address === address)?.labels ?? null;

/** The place behind a branch label: `here`, where pane `p` (a panes() entry,
 *  or { app, cwd, terminal } for a terminal without one) works by paneCwd(),
 *  as { on, cwd }, or null when nothing says. `on` is the machine in the
 *  terminal's address. */
export function places(p) {
  const on = p.terminal?.includes("/") ? p.terminal.split("/")[0] : null;
  const cwd = paneCwd(p, p.terminal ? labelsOf(p.terminal) : null);
  return { here: cwd ? { on, cwd } : null };
}

/** Keeps one view's branch label fresh. Call tick() from a timer with the
 *  label's places() and whether its pane is busy (a turn, or a program other
 *  than a shell or an agent in front). It looks again at a place never
 *  looked at, when the pane stops being busy, and when older than 30 s while
 *  the window is in front; and calls cx.notify() when what the label would
 *  show changes. */
export class Watch {
  busy = false;
  shown = null;

  tick(cx, { here }, busy) {
    const ended = this.busy && !busy;
    this.busy = busy;
    const now = Date.now(), active = window()?.active;
    if (here) {
      const at = cache.get(placeKey(here.on, here.cwd))?.at ?? 0;
      if (!at || ended || (active && now - at > FALLBACK)) {
        cx.spawn(async (cx) => {
          await look(here);
          this.sync(cx, here);
        });
      }
    }
    this.sync(cx, here);
  }

  sync(cx, here) {
    const s = JSON.stringify([here, known(here) ?? null]);
    if (s !== this.shown) {
      this.shown = s;
      cx.notify();
    }
  }
}
