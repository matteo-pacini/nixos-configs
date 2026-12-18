// Worktree ▸, on space-tree's agent menu and on pane-menu's: its second popup
// (pane-menu's { worktree: { terminal, shell } }) lists every checkout of the
// repo the terminal works in, under a field that filters them, and a click
// starts another agent of the same kind in one of them (a shell, for a shell),
// as a new tab in the terminal's space; the terminal itself is left as it is.
// New worktree makes a checkout and opens it the same way. What git is asked
// and what is made of the answers lives here. No drawing here, so Node tests
// can load it.

import { machines, openOverlay } from "herdr";
import { paneCwd, folderName } from "./place.js";
import { agentName } from "./name.js";

/** How long the list (PROBE_MS), the changed-file counts (DIRTY_MS) and
 *  making a checkout (CREATE_MS) may take, in ms. */
export const PROBE_MS = 15000;
export const DIRTY_MS = 20000;
export const CREATE_MS = 600000;
/** How many checkout rows the popup shows before its list scrolls, and that list's height. */
export const LIST_ROWS = 6;
const ROW = 31;
const SUB_ROW = 44;
export const LIST_H = LIST_ROWS * SUB_ROW;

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
 * the ones whose folder is gone last. Every checkout, each
 * { path, label (the branch, or "@ <sha>" detached), hint, sub, disabled }.
 */
export function worktreeRows(list, occ, dirty) {
  const rank = (w) => (w.current ? 0 : w.prunable != null ? 3 : w.main ? 1 : 2);
  const sorted = [...list].sort((x, y) => rank(x) - rank(y) || y.at - x.at);
  return sorted.map((w) => {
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
}

/** Whether worktreeRows' `row` matches what was typed in the popup's field,
 *  `q`: its branch or its folder's name holds it, case ignored. An empty `q`
 *  matches every row. */
export function matches(row, q) {
  const s = q.trim().toLowerCase();
  return !s || `${row.label} ${row.path.split("/").pop()}`.toLowerCase().includes(s);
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

/** The popup's height: its field, LIST_ROWS checkouts with their sub line,
 *  the line under them, New worktree… and Remove this worktree…, and a
 *  two-line note. A popup is only as tall as its items, so a shorter list
 *  shrinks it. */
export const worktreeHeight = () => 10 + 32 + 6 + LIST_H + 9 + 2 * ROW + 50;

/**
 * The Worktree item of space-tree's agent menu and of pane-menu's, for `p`:
 * `p.menu` is the terminal's address; `p.git` is what is known of its folder,
 * "repo", "unknown" or "none" (the menus leave the item out then); `p.shell`
 * says the terminal is no agent, so the popup starts shells. Off, saying so,
 * while git is unknown and the terminal is on another machine that is away;
 * else it opens the popup of checkouts.
 */
export function worktreeItem(p) {
  const on = machineOf(p.menu);
  const away = Boolean(on) && p.git !== "repo" && machines().find((m) => (m.name ?? null) === on)?.layout === "unavailable";
  return {
    label: "Worktree",
    icon: "git-branch",
    hint: away ? `${on} is away` : "▸",
    disabled: away,
    act: () => openOverlay({ mod: "pane-menu", kind: "popup", width: 340, height: worktreeHeight(),
      props: { worktree: { terminal: p.menu, ...(p.shell ? { shell: true } : {}) } } }),
  };
}

// --- New worktree: the dialog pane-menu draws for { create } ---

/** The folder checkouts are made in, from the text of herdr-app's
 *  settings.json (`raw`, null when there is none): its `worktrees.directory`,
 *  else ~/.herdr/worktrees, as the shipped worktree mod reads it. `~` is left
 *  for CREATE to expand on the repo's machine. Throws, saying why, when the
 *  setting isn't an absolute path or one under `~/`. */
export function worktreesDir(raw) {
  const dir = (raw === null ? {} : JSON.parse(raw))?.worktrees?.directory ?? "~/.herdr/worktrees";
  if (typeof dir !== "string" || !dir.trim()) throw new Error("worktrees.directory must be a non-empty path.");
  if (!(dir.startsWith("/") || dir === "~" || dir.startsWith("~/"))) throw new Error("worktrees.directory must be an absolute path or start with ~/.");
  return dir.replace(/\/+$/, "") || "/";
}

/** The repo's name from its git folder (parseWorktrees' `common`): the main
 *  checkout's folder, or for a bare repo kept as <project>/.bare, the project's. */
export function repoName(common) {
  const main = common.endsWith("/.git") ? common.slice(0, -5) : common;
  const parts = main.split("/");
  return parts.at(-1) === ".bare" ? parts.at(-2) : parts.at(-1);
}

/** The folder name the shipped worktree mod gives branch `branch`'s checkout:
 *  letters, digits, `.`, `_` and `-` kept, runs of anything else one `-`; a
 *  branch of symbols alone gets a hash of its name. */
export function slug(branch) {
  const normalized = branch.normalize("NFC");
  const name = normalized.replace(/[^\p{L}\p{M}\p{N}._-]+/gu, "-").replace(/^-+|-+$/g, "");
  if (name) return name;
  // A hash, so branches of symbols alone don't share a folder.
  let hash = 2166136261;
  for (const char of normalized) hash = Math.imul(hash ^ char.codePointAt(0), 16777619);
  return `branch-${(hash >>> 0).toString(16).padStart(8, "0")}`;
}

/** Makes branch $2's checkout in <$1>/<the repo's name>/<$3>, run in a folder
 *  of the repo: $1 is worktreesDir()'s (`~` is the machine's home), $3 is
 *  slug($2). A branch that exists is checked out; a new one starts from that
 *  folder's HEAD. Prints the checkout's path last; exits non-zero, git's
 *  error on stderr, when git refuses. One exec, so a dialog closed meanwhile
 *  can't leave it half done. */
export const CREATE = `
case $1 in "~") dir=$HOME ;; "~/"*) dir=$HOME/\${1#"~/"} ;; *) dir=$1 ;; esac
common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 1
main=\${common%/.git}
name=\${main##*/}
if [ "$name" = .bare ]; then main=\${main%/.bare}; name=\${main##*/}; fi
path=$dir/$name/$3
if git show-ref --verify --quiet "refs/heads/$2"; then git worktree add "$path" "$2" || exit 1
else git worktree add -b "$2" "$path" HEAD || exit 1; fi
printf '%s\\n' "$path"
`;
