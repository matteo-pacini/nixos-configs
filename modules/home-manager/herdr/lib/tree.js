// The sidebar tree's shape, without drawing: which state is most urgent, the
// space.move calls a drag comes to, and the next agent to go to.
// mods/space-tree draws it.

const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };

/** The most urgent of `statuses` (blocked > done > working > idle), or null. */
export const top = (statuses) => statuses.reduce((m, s) => ((RANK[s] ?? 0) > (RANK[m] ?? 0) ? s : m), null);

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

/** The space.move arguments for dropping space `from` on space `to`, two of
 *  one machine's space ids (`ids`, as spaces() has them); `offset` as in
 *  moves(). */
export function drop(ids, from, to, offset) {
  return moves(ids, moved(ids, ids.indexOf(from), ids.indexOf(to)), offset);
}

/** Whether space row `from` may be dropped on `to`, each { machine, id }:
 *  spaces move among their own machine's spaces. */
export function accepts(from, to) {
  return from.machine === to.machine && from.id !== to.id;
}

/** The agent to go to next among `list` (agents in the tree's order): the one
 *  after the focused one, else the first; null when `list` is empty. */
export function next(list) {
  if (!list.length) return null;
  return list[(list.findIndex((a) => a.focused) + 1) % list.length];
}
