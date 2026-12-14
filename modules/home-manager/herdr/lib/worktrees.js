// Worktree ▸ on space-tree's agent menu: its second popup (pane-menu's
// { worktree: { terminal } }) lists the checkouts of the repo the agent works
// in, and a click starts another agent of the same kind in one of them, as a
// new tab in the agent's space; the agent itself is left as it is. What git is
// asked and what is made of the answers lives here. No drawing here, so Node
// tests can load it.

import { machines, openOverlay } from "herdr";
import { paneCwd, folderName } from "./place.js";
import { agentName } from "./name.js";

/** How long the list (PROBE_MS) and the changed-file counts (DIRTY_MS) may take, in ms. */
export const PROBE_MS = 15000;
export const DIRTY_MS = 20000;
/** The most checkouts the popup lists, the agent's own included. */
export const MAX_ROWS = 10;
const ROW = 31;
const SUB_ROW = 44;

const machineOf = (address) => (address?.includes("/") ? address.split("/")[0] : null);

/** The list, run in the agent's folder: git=none outside a repo; else top
 *  (the checkout it is in), common (the repo's git folder), super (the
 *  superproject's checkout, set inside a submodule), then `--list--` and
 *  `git worktree list --porcelain`, then `--refs--` and each branch with its
 *  last commit's time. Exits non-zero, git's error on stderr, when the list
 *  fails. */
export const WORKTREE_PROBE = `
git rev-parse --absolute-git-dir >/dev/null 2>&1 || { echo git=none; exit 0; }
echo git=yes
echo "top=$(git rev-parse --show-toplevel)"
echo "common=$(git rev-parse --path-format=absolute --git-common-dir)"
echo "super=$(git rev-parse --show-superproject-working-tree)"
echo --list--
git worktree list --porcelain || exit 1
echo --refs--
git for-each-ref --format='%(refname:lstrip=2)%09%(committerdate:unix)' refs/heads
exit 0
`;

/** How many paths `git status --porcelain` lists in each folder given as an
 *  argument: a line "<count>\\t<folder>" each, 0 where git fails. */
export const DIRTY_PROBE = `
for p; do n=$(git -C "$p" status --porcelain 2>/dev/null | wc -l); printf '%s\\t%s\\n' $n "$p"; done
`;

/**
 * WORKTREE_PROBE's stdout as { git: "none" }, or { git: "yes", top, common,
 * super, list }: `list` holds git's checkouts in its order, bare ones left
 * out, each { path, sha, branch (null: detached), locked, prunable (null, or
 * git's reason, "" when it gives none), main (the first checkout, when it isn't
 * bare), current (the one at `top`), at (its branch's last commit, unix s; 0
 * detached) }. A path holding a newline breaks it.
 */
export function parseWorktrees(text) {
  const [head, rest = ""] = text.split("\n--list--\n");
  const f = {};
  for (const line of head.split("\n")) {
    const at = line.indexOf("=");
    if (at > 0) f[line.slice(0, at)] = line.slice(at + 1);
  }
  if (f.git !== "yes") return { git: "none" };
  const [porcelain, refs = ""] = rest.split("\n--refs--\n");
  const when = new Map(refs.split("\n").filter(Boolean).map((l) => l.split("\t")).map(([b, at]) => [b, Number(at) || 0]));
  const reason = (lines, word) => {
    const l = lines.find((x) => x === word || x.startsWith(`${word} `));
    return l === undefined ? null : l.slice(word.length + 1);
  };
  const list = [];
  porcelain.split(/\n\n+/).forEach((block, i) => {
    const lines = block.split("\n").filter(Boolean);
    const path = lines.find((l) => l.startsWith("worktree "))?.slice(9);
    if (!path || lines.includes("bare")) return;
    const branch = lines.find((l) => l.startsWith("branch "))?.slice(7).replace(/^refs\/heads\//, "") ?? null;
    list.push({
      path,
      sha: lines.find((l) => l.startsWith("HEAD "))?.slice(5) ?? "",
      branch,
      locked: reason(lines, "locked"),
      prunable: reason(lines, "prunable"),
      main: i === 0,
      current: short(path) === short(f.top),
      at: branch ? (when.get(branch) ?? 0) : 0,
    });
  });
  return { git: "yes", top: f.top, common: f.common, super: f.super ?? "", list };
}

/** DIRTY_PROBE's stdout as a Map of folder -> changed paths. */
export function parseDirty(text) {
  const out = new Map();
  for (const line of text.split("\n")) {
    const at = line.indexOf("\t");
    if (at > 0) out.set(line.slice(at + 1), Number(line.slice(0, at)) || 0);
  }
  return out;
}

const inside = (folder, dir) => folder === dir || folder.startsWith(dir.endsWith("/") ? dir : `${dir}/`);
// git gives macOS's /tmp, /var and /etc as their real /private/… paths; a
// shell's reported folder may keep the short name.
const short = (path) => path.replace(/^\/private(?=\/(?:tmp|var|etc)(?:\/|$))/, "");

/**
 * The other agents working in each checkout of `list` (parseWorktrees'):
 * a Map of path -> their names. An agent counts for the checkout whose path
 * is the longest that holds its folder (paneCwd of its pane, else of its
 * terminal), on machine `on` (null: this computer) only; `self` (an address)
 * is left out. `agents`, `panes`, `terms`: agents(), panes(), terminals().
 */
export function occupants(list, { agents, panes, terms, self, on }) {
  const out = new Map();
  for (const a of agents) {
    if (a.address === self || machineOf(a.address) !== (on ?? null)) continue;
    const term = terms.find((k) => k.address === a.address);
    const pane = panes.find((p) => p.pane === a.pane);
    const folder = pane ? paneCwd(pane, term?.labels) : term ? paneCwd({ app: term.report?.app, cwd: term.cwd }, term.labels) : null;
    if (!folder) continue;
    const home = list.filter((w) => inside(short(folder), short(w.path))).sort((x, y) => y.path.length - x.path.length)[0];
    if (home) out.set(home.path, [...(out.get(home.path) ?? []), agentName(a, term)]);
  }
  return out;
}

/**
 * The popup's rows from `list` (parseWorktrees'), `occ` (occupants()) and
 * `dirty` (parseDirty(), null until known): the current checkout, then the
 * main one, then the rest by their branch's last commit, newest first, with
 * the ones whose folder is gone last. At most MAX_ROWS, the current one
 * always among them. { rows, more (how many left out still have their
 * folder) }; each row is
 * { path, label (the branch, or "@ <sha>" detached), hint, sub, disabled }.
 */
export function worktreeRows(list, occ, dirty) {
  const rank = (w) => (w.current ? 0 : w.prunable != null ? 3 : w.main ? 1 : 2);
  const sorted = [...list].sort((x, y) => rank(x) - rank(y) || y.at - x.at);
  const rows = sorted.slice(0, MAX_ROWS).map((w) => {
    const n = dirty?.get(w.path) ?? 0;
    const who = occ.get(w.path) ?? [];
    const sub = [
      folderName(w.path, null),
      ...(n ? [`${n} changed`] : []),
      ...(who.length ? [`in use by ${who.length === 1 ? who[0] : `${who.length} agents`}`] : []),
    ].join(" · ");
    const hint = w.current ? "here" : w.prunable != null ? "folder gone" : w.main ? "main" : w.locked != null ? "locked" : "";
    return { path: w.path, label: w.branch ?? `@ ${w.sha.slice(0, 7)}`, hint, sub, disabled: w.current || w.prunable != null };
  });
  return { rows, more: sorted.slice(MAX_ROWS).filter((w) => w.prunable == null).length };
}

/** The row a rejected list leaves, `ms` after it started, as { hint, sub }:
 *  "took over 15 s" once PROBE_MS have gone by; "folder gone" when exec says
 *  the agent's folder isn't there; "<on> is away" when the agent is on
 *  another machine, `on`, that herdr reports unavailable (`away`); else no
 *  hint. `sub` is exec's own words, except for the time limit. */
export function probeFailure(err, ms, on, away) {
  if (ms >= PROBE_MS) return { hint: "took over 15 s", sub: null };
  const said = String(err?.message ?? err);
  if (/no such (file|folder|directory)/i.test(said)) return { hint: "folder gone", sub: said };
  return { hint: on && away ? `${on} is away` : "", sub: said };
}

/** The popup's height: room for MAX_ROWS checkouts with their sub line,
 *  a status row and New worktree…, the line above it and the note. A popup
 *  is only as tall as its items, so a shorter list shrinks it. */
export const worktreeHeight = () => MAX_ROWS * SUB_ROW + 2 * ROW + 10 + 9 + 50;

/**
 * The agent menu's Worktree item, for `p`, the menu's props: `p.git` is what
 * the sidebar knows of the agent's folder, "repo", "unknown" or "none" (the
 * menu leaves the item out then). Off, saying so, while git is unknown and
 * the agent is on another machine that is away; else it opens the popup of
 * checkouts.
 */
export function worktreeItem(p) {
  const on = machineOf(p.menu);
  const away = Boolean(on) && p.git !== "repo" && machines().find((m) => (m.name ?? null) === on)?.layout === "unavailable";
  return {
    label: "Worktree",
    icon: "git-branch",
    hint: away ? `${on} is away` : "▸",
    disabled: away,
    act: () => openOverlay({ mod: "pane-menu", kind: "popup", width: 320, height: worktreeHeight(), props: { worktree: { terminal: p.menu } } }),
  };
}
