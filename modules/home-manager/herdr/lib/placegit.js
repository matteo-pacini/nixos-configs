// The git behind the branch labels pane-header and agent-peek draw. Module
// code is shared by every copy of a mod, so N headers on one place cause one
// git run. No drawing here, so Node tests can load it.

import { panes, spaces, terminals, shared, window } from "herdr";
import { gitInfo } from "./git.js";
import { HOMES, paneCwd, place, placeKey } from "./place.js";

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

/** The space whose tabs hold `tab`, or null. */
export const spaceOf = (tab) => (tab == null ? null : spaces().find((s) => (s.tabs ?? []).some((c) => c.id === tab)) ?? null);

/** The places behind a branch label, each { on, cwd } or null: `here`, where
 *  pane `p` (a panes() entry, or { app, cwd, terminal } for a terminal
 *  without one) works by paneCwd(), and `home`, where `space` is by
 *  lib/place.js place(). `on` is the space's machine, else the one in the
 *  terminal's address. */
export function places(p, space) {
  const on = space ? space.machine ?? null : p.terminal?.includes("/") ? p.terminal.split("/")[0] : null;
  const cwd = paneCwd(p, p.terminal ? labelsOf(p.terminal) : null);
  const gone = (dir) => known({ on, cwd: dir }) === null;
  const home = space && place(space, panes(), shared(HOMES), gone, labelsOf);
  return { here: cwd ? { on, cwd } : null, home: home ? { on, cwd: home } : null };
}

/** Keeps one view's branch label fresh. Call tick() from a timer with the
 *  label's places() and whether its pane is busy (a turn, or a program other
 *  than a shell or an agent in front). It looks again at a place never
 *  looked at, at `here` when the pane stops being busy, and at one older than
 *  30 s while the window is in front; and calls cx.notify() when what the
 *  label would show changes. */
export class Watch {
  busy = false;
  shown = null;

  tick(cx, { here, home }, busy) {
    const ended = this.busy && !busy;
    this.busy = busy;
    const now = Date.now(), active = window()?.active;
    for (const pl of [here, home]) {
      if (!pl) continue;
      const at = cache.get(placeKey(pl.on, pl.cwd))?.at ?? 0;
      if (!at || (pl === here && ended) || (active && now - at > FALLBACK)) {
        cx.spawn(async (cx) => {
          await look(pl);
          this.sync(cx, here, home);
        });
      }
    }
    this.sync(cx, here, home);
  }

  sync(cx, here, home) {
    // undefined and null draw differently for the space (badge()), and
    // JSON would turn both into null.
    const a = known(home);
    const s = JSON.stringify([here, home, known(here), a === undefined ? "?" : a]);
    if (s !== this.shown) {
      this.shown = s;
      cx.notify();
    }
  }
}
