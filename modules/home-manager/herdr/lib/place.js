// Where a space is, and where each of its panes works: the one rule
// space-tree, space-menu, status-bar, pane-header and agent-peek share.
// No drawing here, so Node tests can load it.

import { relation } from "./pr.js";

/** The shared() key of the pinned homes: { [space id]: folder }. Per app
 *  home: another computer's window keeps its own. */
export const HOMES = "space.homes";

/** Labels Claude Code's status line sets (scripts/claude-statusline.sh):
 *  the agent's working folder (`workspace.current_dir`), and the worktree it
 *  entered (`worktree.path`, `worktree.branch`), absent outside one. */
export const DIR = "agent.dir";
export const WORKTREE = "agent.worktree";
export const WORKTREE_BRANCH = "agent.worktree_branch";

/** Where pane `p` (a panes() entry) works: for Claude Code, the folder its
 *  status line reports, else the worktree it entered, else the pane's live
 *  folder; for anything else the live folder. `labels`: its terminal's
 *  labels. null when nothing says. A Claude Code agent's process stays where
 *  it started, so its `cwd` misses a `cd` or a worktree it entered. */
export function paneCwd(p, labels) {
  if (p?.app === "claude-code") return labels?.[DIR] || labels?.[WORKTREE] || p.cwd || null;
  return p?.cwd || null;
}

/** Where `space` is by the live rule: its first pane with a folder, in tab
 *  order, else the folder it was made in. `ps`: panes(); `labelsOf(terminal)`
 *  gives a terminal's labels (paneCwd). */
export function livePlace(space, ps, labelsOf = () => null) {
  const tabs = new Set((space.tabs ?? []).map((c) => c.id));
  for (const p of ps) {
    if (!tabs.has(p.tab)) continue;
    const cwd = paneCwd(p, p.terminal ? labelsOf(p.terminal) : null);
    if (cwd) return cwd;
  }
  return space.folder || null;
}

/** Where `space` is: its pinned home (`homes`, shared(HOMES)) unless
 *  `gone(folder)` says that folder is no longer there, else the live rule. */
export function place(space, ps, homes, gone = () => false, labelsOf = () => null) {
  const pin = homes?.[space.id];
  return pin && !gone(pin) ? pin : livePlace(space, ps, labelsOf);
}

/** The key one place's git is kept under: JSON [machine (null: this
 *  computer), folder]. */
export const placeKey = (on, cwd) => JSON.stringify([on ?? null, cwd]);

/** What a pane's branch label says, from `g` (the pane's lib/git.js info,
 *  null outside git) and `a` (its space's: null outside git, undefined until
 *  known). null: no label. Else { kind: "same" | "worktree" | "repo",
 *  repo (the repo's name), branch (null: detached), sha (short commit,
 *  for a detached one), ahead, behind }. */
export function badge(g, a) {
  if (!g) return null;
  const kind = a === undefined ? "same" : relation(g, a);
  return { kind, repo: g.name, branch: g.branch, sha: g.oid ? g.oid.slice(0, 7) : null, ahead: g.ahead, behind: g.behind };
}

/** The other checkouts a space's panes work in: `a` is the space's git info,
 *  `gs` its panes' (null outside git). Each checkout once, in `gs`' order,
 *  as badge()s; the space's own checkout and folders outside git are left
 *  out. */
export function elsewhere(a, gs) {
  const seen = new Set(), out = [];
  for (const g of gs) {
    if (!g || (a && relation(g, a) === "same")) continue;
    const k = `${g.repo}\0${g.top}`;
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(badge(g, a ?? null));
  }
  return out;
}
