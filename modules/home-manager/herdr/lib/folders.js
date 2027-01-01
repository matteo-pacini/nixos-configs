// The folders a new terminal in a space can start in. No drawing and no
// herdr calls, so Node tests can load it.

import { paneCwd, folderName, shortFolder } from "./place.js";

const inSpace = (space, panes) => {
  const tabs = new Map((space?.tabs ?? []).map((c, i) => [c.id, i]));
  return panes.filter((p) => p.terminal && tabs.has(p.tab));
};

/** Where the terminal last on screen in `space` works, or null. `labelsOf`
 *  gives a terminal's labels by address. */
export function lastFolder(space, panes, labelsOf) {
  const tab = space?.tabs?.find((c) => c.active)?.id;
  const ps = inSpace(space, panes).filter((p) => p.tab === tab);
  const p = ps.find((x) => x.zoomed) ?? ps.find((x) => x.focused) ?? ps[0] ?? inSpace(space, panes)[0];
  return p ? paneCwd(p, labelsOf(p.terminal)) : null;
}

/** The folders terminals in `space` work in, each once: [{ path, count }],
 *  the one last on screen first, then by how many work there. */
export function folders(space, panes, labelsOf) {
  const n = new Map();
  for (const p of inSpace(space, panes)) {
    const cwd = paneCwd(p, labelsOf(p.terminal));
    if (cwd) n.set(cwd, (n.get(cwd) ?? 0) + 1);
  }
  const last = lastFolder(space, panes, labelsOf);
  return [...n].map(([path, count]) => ({ path, count })).sort((a, b) => (b.path === last) - (a.path === last) || b.count - a.count);
}

const RECENT = 6;
// About how many characters of a folder fit in the popup, beside its hint.
const NAME_CHARS = 30;

/** What New agent… lists: [{ name, rows: [{ path, name, hint?, typed? }] }].
 *  `here` is folders(), `recent` other folders, most used first, `typed` what
 *  the field holds: it filters both, and a path (from "/" or "~") that isn't
 *  listed comes first, as typed. */
export function listed({ here, recent, typed }) {
  const q = typed.toLowerCase();
  const row = (path, hint) => ({ path, name: shortFolder(folderName(path, null), NAME_CHARS), ...(hint ? { hint } : {}) });
  const fits = (r) => r.name.toLowerCase().includes(q) || r.path.toLowerCase().includes(q);
  const mine = here.map((f) => row(f.path, `${f.count} terminal${f.count === 1 ? "" : "s"}`)).filter(fits);
  const used = new Set(here.map((f) => f.path));
  const other = recent.filter((p) => !used.has(p)).map((p) => row(p)).filter(fits).slice(0, RECENT);
  const path = /^[~/]/.test(typed) && ![...mine, ...other].some((r) => r.name === typed || r.path === typed);
  return [
    { name: "This path", rows: path ? [{ path: typed, name: typed, typed: true }] : [] },
    { name: "In this space", rows: mine },
    { name: "Recent", rows: other },
  ].filter((g) => g.rows.length);
}
