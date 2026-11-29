// The sidebar tree's shape, without drawing: which spaces share a folder row,
// what a checkout row is called, which agents hang under a space, and the
// space.move calls a drag comes to. mods/space-tree draws it.

import { plain } from "./git.js";

const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };

/** The most urgent of `statuses` (blocked > done > working > idle), or null. */
export const top = (statuses) => statuses.reduce((m, s) => ((RANK[s] ?? 0) > (RANK[m] ?? 0) ? s : m), null);

/** The folder rows for `rows`, spaces as [{ w (a spaces() entry), g (its
 *  lib/git.js info, or null outside git) }] in the spaces' order. Spaces in
 *  one repo on one machine share a folder; a space outside git is a folder of
 *  its own. Folders come in the order of their first space; within one, the
 *  main checkout's spaces lead, then linked worktrees.
 *  Each is { key, machine (null: this computer), repo (the repo's name, or
 *  null outside git), rows, single }. `single`: its only row is the folder
 *  row itself. */
export function folders(rows) {
  const out = [], by = new Map();
  for (const r of rows) {
    const key = r.g ? r.g.repo : `space:${r.w.id}`;
    if (!by.has(key)) {
      by.set(key, { key, machine: r.w.machine ?? null, repo: r.g?.name ?? null, rows: [] });
      out.push(by.get(key));
    }
    by.get(key).rows.push(r);
  }
  for (const f of out) {
    f.rows = [...f.rows.filter((r) => !r.g?.linked), ...f.rows.filter((r) => r.g?.linked)];
    f.single = f.rows.length === 1;
  }
  return out;
}

const same = (a, b) => (a ?? "").toLowerCase().replace(/[^a-z0-9]+/g, "-") === (b ?? "").toLowerCase().replace(/[^a-z0-9]+/g, "-");

/** What a checkout row (`r`, in a repo) shows: { name, branch, quiet }.
 *  `name`: the space's, only when somebody named it something its branch and
 *  repo don't already say (a worktree's space is named after its branch).
 *  `branch`: null when detached. `quiet`: the main checkout on master/main,
 *  drawn in dim. */
export function label(r) {
  const { w, g } = r;
  const named = w.named && !same(w.name, g.branch) && !same(w.name, g.name);
  return { name: named ? w.name : null, branch: g.branch, quiet: !g.linked && plain(g.branch) };
}

/** `list` with the item at `from` taking the place of the one at `to`. */
export function moved(list, from, to) {
  const out = [...list];
  out.splice(to, 0, out.splice(from, 1)[0]);
  return out;
}

/** The space.move arguments that turn `current` into `wanted`, both one
 *  machine's space ids in order; `offset`: where that machine's first space
 *  is in spaces(). Each move takes the earlier ones into account, so run
 *  them in order. */
export function moves(current, wanted, offset) {
  const now = [...current], out = [];
  wanted.forEach((id, at) => {
    if (now[at] === id) return;
    now.splice(at, 0, now.splice(now.indexOf(id), 1)[0]);
    out.push({ id, index: offset + at + 1 });
  });
  return out;
}

/** The space.move arguments for dropping `from` on `to`, two rows of the
 *  folders `mine` (one machine's, from folders()): { kind: "folder", key } to
 *  move a whole folder, { kind: "space", key (the folder's), id } to move a
 *  space within its folder. `ids`: that machine's space ids as spaces() has
 *  them; `offset` as in moves(). */
export function drop(mine, from, to, ids, offset) {
  const at = (key) => mine.findIndex((f) => f.key === key);
  let next = mine;
  if (from.kind === "folder") next = moved(mine, at(from.key), at(to.key));
  else {
    const f = mine[at(from.key)], row = (id) => f.rows.findIndex((r) => r.w.id === id);
    next = mine.map((k) => (k === f ? { ...f, rows: moved(f.rows, row(from.id), row(to.id)) } : k));
  }
  const wanted = next.flatMap((f) => f.rows.map((r) => r.w.id));
  // Spaces the tree doesn't show yet keep their place after the rest.
  return moves(ids, [...wanted, ...ids.filter((id) => !wanted.includes(id))], offset);
}

/** Whether row `from` may be dropped on row `to`. A row is { kind, machine,
 *  key, id?, fixed? }; `fixed` (a main checkout) neither moves nor makes
 *  room. Folders move among their machine's folders, spaces within their
 *  folder. */
export function accepts(from, to) {
  if (from.fixed || to.fixed || from.machine !== to.machine || from.kind !== to.kind) return false;
  if (from.kind === "folder") return from.key !== to.key;
  return from.key === to.key && from.id !== to.id;
}

/** The agent to go to next among `list` (agents in the tree's order): the one
 *  after the focused one, else the first; null when `list` is empty. */
export function next(list) {
  if (!list.length) return null;
  return list[(list.findIndex((a) => a.focused) + 1) % list.length];
}
