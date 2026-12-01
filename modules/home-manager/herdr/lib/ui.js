// Small pieces several mods draw or read the same way.

import { div, svg, image } from "gpui-kit";
import { exec, focused, layout, panes, spaces, window } from "herdr";
import { setWarm } from "./warm.js";

/** A program's icon (`program` as herdr reports it: { icon, tint }) at `size`
 *  px, tinted `color` when it's a tintable SVG; null when it has none. */
export function icon(program, size, color) {
  if (!program?.icon) return null;
  return program.tint ? svg(program.icon).size(size).flex_none().text_color(color) : image(program.icon).w(size).h(size).flex_none();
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
 *  branch with it, lib/warm.js) and goes no further, nor does its press: a
 *  window would take that for a drag. */
export function warmSwitch(t, id, address, w, hovered) {
  const filled = ["warm", "refreshing", "working"].includes(w.kind);
  const bare = !w.on && !hovered;
  const color = filled ? t.ansi2 : w.kind === "cold" ? t.ansi3 : bare || w.kind === "short" ? t.dim : t.muted;
  return div().id(id).flex_none().px(bare ? 3 : 8).h(20).rounded(6).flex().items_center().gap(5)
    .text_size(11).font_semibold().text_color(color)
    .when(filled, (el) => el.bg(t.ansi2 + "26"))
    .when(!filled && !bare, (el) => el.border_1().border_color(w.kind === "cold" ? t.ansi3 + "66" : w.kind === "short" ? t.border : t.input))
    .when(w.kind !== "short", (el) => el.cursor_pointer().hover((s) => s.bg(color + (filled ? "40" : "1a"))))
    .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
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
