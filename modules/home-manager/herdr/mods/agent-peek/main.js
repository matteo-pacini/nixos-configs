// The bar on top of a sub-agent's peek dialog, which space-tree opens over the
// agent's terminal: who it is, the branch label of where it works
// (lib/placegit.js), how it's doing and who started it, the
// keep-cache-warm switch on a Claude Code agent (lib/warm.js), ↗ to go to its
// pane (or, without one, keep it as a tab of the shown space) and ✕ to close.
// Props: { terminal, overlay }.
// Derived from herdr-app's shipped `peek` mod, whose bar this one replaces
// for the sidebar: a layout can't replace Herdr's own.

import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { agents, terminals, panes, run, theme, props, closeOverlay } from "herdr";
import { icon, warmSwitch, branchLabel } from "./lib/ui.js";
import { warmth, branch } from "./lib/warm.js";
import { NAME } from "./lib/name.js";
import { badge } from "./lib/place.js";
import { Watch, known, places, spaceOf } from "./lib/placegit.js";

const SPIN = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
const WORDS = { working: "working", blocked: "needs you", done: "finished", idle: "idle" };

// The places behind the terminal's branch label (lib/placegit.js places()):
// its pane, else the terminal itself; the space of the nearest pane up its
// parent chain, else none, which draws the label as the space's own.
function where(all, k) {
  const ps = panes();
  const own = ps.find((p) => p.terminal === k.address);
  let pane = own;
  // Bounded: a parent chain is not trusted to end.
  for (let x = k, n = 0; !pane && x?.parent && n < 32; n++) {
    x = all.find((y) => y.address === x.parent);
    pane = x && ps.find((p) => p.terminal === x.address);
  }
  return places(own ?? { app: k.report?.app, cwd: k.cwd, terminal: k.address }, spaceOf(pane?.tab));
}

export default class AgentPeek extends View {
  init(_props, cx) {
    this.hovered = false;
    // The switch counts the cache down in minutes.
    cx.timer.every(30000, (cx) => cx.notify());
    this.watch = new Watch();
    cx.timer.every(1000, (cx) => {
      const { terminal } = props() ?? {};
      const all = terminals();
      const k = all.find((x) => x.address === terminal);
      if (!k) return;
      const st = agents().find((a) => a.address === terminal)?.status ?? k.status;
      this.watch.tick(cx, where(all, k), st === "working");
    });
  }

  button(t, id, label, onClick) {
    return div()
      .id(id)
      .px(8)
      .py(2)
      .rounded(5)
      .text_color(t.muted)
      .cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        onClick();
      })
      .child(label);
  }

  render() {
    const t = theme();
    const { terminal, overlay } = props() ?? {};
    const all = terminals();
    const k = all.find((x) => x.address === terminal);
    const st = agents().find((a) => a.address === terminal)?.status ?? k?.status ?? null;
    const pic = icon(k?.program, 14, t.foreground);
    const parent = k?.parent ? all.find((p) => p.address === k.parent) : null;
    const home = panes().find((p) => p.terminal === terminal);
    const glyph = st === "working" ? SPIN[0] : st === "idle" ? "○" : st ? "●" : "·";
    const warm = k?.report?.app === "claude-code" ? warmth(k.labels, st, Date.now(), branch(all, terminal)) : null;
    const pl = k ? where(all, k) : {};
    const b = badge(known(pl.here), known(pl.home));
    return h_flex()
      .size_full()
      .px(12)
      .gap(8)
      .items_center()
      .bg(t.surface)
      .border_b(1)
      .border_color(t.border)
      .text_size(12)
      .on_hover((hovered, cx) => { this.hovered = hovered; cx.notify(); })
      .child(div().w(12).flex_none().text_color(t[st] ?? t.dim).when(st === "working", (el) => el.frames(SPIN, 90)).child(glyph))
      .when(Boolean(pic), (el) => el.child(pic))
      .child(div().truncate().font_semibold().text_color(t.foreground).child(k?.labels?.[NAME] || k?.name || k?.template || k?.program?.name || terminal || ""))
      .when(Boolean(b), (el) => el.child(branchLabel(t, "peek-branch", b)))
      .when(Boolean(st), (el) => el.child(div().flex_none().text_color(t[st] ?? t.dim).child(WORDS[st] ?? st)))
      .when(Boolean(parent), (el) => el.child(div().truncate().text_color(t.dim).child(`from ${parent.labels?.[NAME] || parent.name || parent.address}`)))
      .child(div().flex_1())
      .when(Boolean(warm), (el) => el.child(warmSwitch(t, "peek-warm", terminal, warm, this.hovered)))
      // Closed first: pane.focus by terminal would pick this dialog's block.
      .child(this.button(t, "keep", home ? "↗ go to" : "↗ keep", () => {
        closeOverlay(overlay);
        run(home ? "pane.focus" : "terminal.keep", home ? { pane: home.pane } : { terminal });
      }))
      .child(this.button(t, "close", "✕", () => closeOverlay(overlay)));
  }
}
