// Where each pane works: the one rule space-tree, status-bar, pane-header and
// agent-peek share. A space is tied to no folder; each of its panes works
// where it is. No drawing here, so Node tests can load it.

import { plain } from "./git.js";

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

/** The key one place's git is kept under: JSON [machine (null: this
 *  computer), folder]. */
export const placeKey = (on, cwd) => JSON.stringify([on ?? null, cwd]);

/** What a pane's branch label says, from `g` (the pane's lib/git.js info,
 *  null outside git). null: no label. Else { kind: "main" | "worktree",
 *  quiet (master/main in a main checkout), repo (the repo's name), branch
 *  (null: detached), sha (short commit, for a detached one), ahead, behind }. */
export function badge(g) {
  if (!g) return null;
  return {
    kind: g.linked ? "worktree" : "main",
    quiet: !g.linked && plain(g.branch),
    repo: g.name,
    branch: g.branch,
    sha: g.oid ? g.oid.slice(0, 7) : null,
    ahead: g.ahead,
    behind: g.behind,
  };
}

// A home folder on any of the machines: Linux's and macOS's, and root's.
const HOME = /^(\/home\/[^/]+|\/Users\/[^/]+|\/root)(?=\/|$)/;

/** How a row names the folder `cwd`: inside a repo (`g`, its lib/git.js
 *  info), the repo's name and the path within its checkout
 *  ("nixos-configs/modules/herdr"); outside one, the path from its home
 *  ("~", "~/notes"), else the whole path. null when `cwd` is. */
export function folderName(cwd, g) {
  if (!cwd) return null;
  const path = cwd.replace(/\/+$/, "") || "/";
  if (g?.top && (path === g.top || path.startsWith(`${g.top}/`))) return `${g.name}${path.slice(g.top.length)}`;
  const home = path.match(HOME)?.[1];
  return home ? `~${path.slice(home.length)}` : path;
}

/** `name` (a folderName()) shortened to fit about `max` characters: its
 *  inner folders give way first ("repo/…/last"), then the end is cut. */
export function shortFolder(name, max) {
  if (!name || name.length <= max) return name;
  const parts = name.split("/");
  if (parts.length > 2) {
    const short = `${parts[0]}/…/${parts[parts.length - 1]}`;
    if (short.length <= max) return short;
  }
  return `${name.slice(0, Math.max(1, max - 1))}…`;
}
