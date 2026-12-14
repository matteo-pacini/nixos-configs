// Small pieces several mods draw or read the same way.

import { div, svg, image } from "gpui-kit";
import { exec, focused, layout, panes, spaces, window, settings, shared } from "herdr";
import { setWarm } from "./warm.js";
import { copy } from "./context.js";

// What a stored color name looks like on a space's avatar and card: one strong
// color per hue, light and dark alike.
export const MARK = { ansi6: "#22a99a", ansi3: "#e3814f", ansi4: "#5b8def", ansi5: "#8b7cf6", ansi2: "#3fae6a", ansi1: "#d9649a" };

/** Space `id`'s color as its avatar and card draw it: the name stored in
 *  shared("space.colors") through MARK, or a hex stored as is. */
export function spaceColor(id, t) {
  const color = (shared("space.colors") ?? {})[id] ?? "ansi6";
  return color.startsWith("#") ? color : (MARK[color] ?? t[color]);
}

/** A program's icon (`program` as herdr reports it: { icon, tint }) at `size`
 *  px, tinted `color` when it's a tintable SVG; null when it has none. */
export function icon(program, size, color) {
  if (!program?.icon) return null;
  return program.tint ? svg(program.icon).size(size).flex_none().text_color(color) : image(program.icon).w(size).h(size).flex_none();
}

/** An agent's state as the sidebar's rows and the peek bar draw it, in a 14
 *  px slot: working turns (`working`), needs you is a question (`blocked`),
 *  done a circled check (`done`), idle a hollow ring (`dim`); empty for
 *  anything else. */
export function stateMark(t, status) {
  const slot = (el) => div().size(14).flex_none().flex().items_center().justify_center().child(el);
  if (status === "working") return slot(svg("mods/space-tree/working.svg").size(13).text_color(t.working).spin(900));
  if (status === "blocked") return slot(svg("mods/space-tree/ask.svg").size(14).text_color(t.blocked));
  if (status === "done") return slot(svg("mods/space-tree/done.svg").size(14).text_color(t.done ?? t.dim));
  if (status === "idle") return slot(div().size(7).rounded(4).border(1.5).border_color(t.idle ?? t.dim));
  return div().size(14).flex_none();
}

/** The node with `id` in a layout tree (as `layout()` returns it), or null. */
export function find(node, id) {
  if (node?.id === id) return node;
  for (const child of node?.children ?? []) {
    const found = find(child, id);
    if (found) return found;
  }
  return null;
}

/** Whether the layout's `sidebar` is down to its icon rail. Goes by its width,
 *  not a flag: dragging its edge narrows it too. */
export const narrow = () => (find(layout(), "sidebar")?.size?.px ?? Infinity) < 160;

/** Opens `url` in the default browser; nothing when it's empty. */
export const openUrl = (url) => {
  if (url) exec(window()?.platform === "macos" ? "open" : "xdg-open", [url]);
};

/** Where the focused terminal is, resolved as the shipped `changes` mod does:
 *  { cwd, on (its machine, null for this one), space (the active space's id) }. */
export function location() {
  const space = spaces().find((s) => s.active), f = focused();
  const pane = f?.pane ? panes().find((p) => p.pane === f.pane) : null;
  const on = f?.pane === null ? (f.terminal?.includes("/") ? f.terminal.split("/")[0] : null) : space?.machine ?? null;
  return { cwd: pane?.cwd || f?.cwd || space?.folder, on, space: space?.id };
}

/** The keep-cache-warm switch for the terminal at `address`, as pane-header
 *  and the agent peek draw it: `w` is warmth()'s answer, `id` the element's
 *  id. Off, it is only its flame until `hovered`. A click toggles it (the
 *  branch with it, lib/warm.js) and goes no further. */
export function warmSwitch(t, id, address, w, hovered) {
  const filled = ["warm", "refreshing", "working"].includes(w.kind);
  const bare = !w.on && !hovered;
  const color = filled ? t.ansi2 : w.kind === "cold" ? t.ansi3 : bare || w.kind === "short" ? t.dim : t.muted;
  return div().id(id).flex_none().px(bare ? 3 : 8).h(20).rounded(6).flex().items_center().gap(5)
    .text_size(11).font_semibold().text_color(color)
    .when(filled, (el) => el.bg(t.ansi2 + "26"))
    .when(!filled && !bare, (el) => el.border_1().border_color(w.kind === "cold" ? t.ansi3 + "66" : w.kind === "short" ? t.border : t.input))
    .when(w.kind !== "short", (el) => el.cursor_pointer().hover((s) => s.bg(color + (filled ? "40" : "1a"))))
    .on_click((_e, cx) => {
      cx.stop_propagation();
      if (w.kind !== "short") setWarm(address, !w.on);
    })
    .when(Boolean(w.tip), (el) => el.tooltip(w.tip))
    .child(w.kind === "refreshing"
      ? svg("mods/workspace-chrome/spinner.svg").size(11).flex_none().spin(900)
      : svg("mods/pane-header/flame.svg").size(11).flex_none())
    .when(!bare, (el) => el.child(w.text));
}

/** A pane's branch label (`b`, lib/place.js badge()), as pane-header and the
 *  agent peek draw it: quiet (muted, branch icon) in a main checkout, the
 *  branch in accent unless it is master/main there; the compare icon and an
 *  ansi5 edge for a linked worktree; ahead/behind after the branch, `@ sha`
 *  when detached. `id` is the element's id, `h` its height. It keeps its
 *  width, up to 320 px. A click copies the branch (the commit, detached) and
 *  goes no further. */
export function branchLabel(t, id, b, h = 19) {
  const mono = settings().font_family ?? "JetBrains Mono";
  const text = b.branch ?? b.sha ?? "";
  const linked = b.kind === "worktree";
  const count = (n, c) => div().flex_none().font_family(mono).text_color(c).child(n);
  const tip = `${b.repo} · ${linked ? "a worktree · " : ""}${b.branch ?? `@ ${b.sha ?? "detached"}`}`;
  return div().id(id).flex().h(h).px(7).gap(5).rounded(5).items_center().flex_none().max_w(320)
    .text_size(10.5)
    .bg(linked ? t.ansi5 + "14" : t.hover)
    .when(linked, (el) => el.border_1().border_color(t.ansi5 + "45"))
    .cursor_pointer()
    .on_click((_e, cx) => {
      cx.stop_propagation();
      if (text) copy(text);
    })
    .tooltip(`${tip}\nClick: copy ${text}`)
    .when(!b.branch, (el) => el.child(div().min_w(0).truncate().font_family(mono).text_color(t.dim).child(`@ ${b.sha ?? "detached"}`)))
    .when(Boolean(b.branch), (el) => el
      .child(svg(`mods/workspace-chrome/${linked ? "git-compare" : "git-branch"}.svg`).size(11).flex_none().text_color(linked ? t.ansi5 : t.muted))
      .child(div().min_w(0).truncate().font_family(mono).text_color(b.quiet ? t.muted : t.accent).child(b.branch)))
    .when(b.ahead > 0, (el) => el.child(count(`↑${b.ahead}`, t.ansi2)))
    .when(b.behind > 0, (el) => el.child(count(`↓${b.behind}`, t.ansi3)));
}
