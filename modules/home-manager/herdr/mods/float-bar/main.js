// The bar on top of an agent's floating shell (lib/float.js opens it over the
// agent's terminal): what the shell runs and whose it is, "Give it its own
// row" and Hide. Hiding closes the dialog only; the shell keeps running. The
// dialog also hides when another terminal comes on screen under it.
// Props: { terminal, agent, overlay }.

import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { closeOverlay, panes, props, settings, terminals, theme } from "herdr";
import { floatRuns, ownRow } from "./lib/float.js";
import { terminalName } from "./lib/name.js";
import { onScreen } from "./lib/stage.js";
import { icon } from "./lib/ui.js";

export default class FloatBar extends View {
  init(_props, cx) {
    cx.timer.every(500, (cx) => {
      if (onScreen() !== props()?.agent) closeOverlay(props().overlay);
      else cx.notify();
    });
  }

  button(t, id, label, filled, act) {
    return div().id(id).flex_none().h(22).px(9).rounded(6).flex().items_center().text_size(11.5).cursor_pointer()
      .when(filled, (el) => el.bg(t.raised).font_medium().text_color(t.foreground))
      .when(!filled, (el) => el.text_color(t.muted))
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => { cx.stop_propagation(); act(cx); })
      .child(label);
  }

  render() {
    const t = theme();
    const { terminal, agent, overlay } = props() ?? {};
    const terms = terminals();
    const k = terms.find((x) => x.address === terminal);
    const pic = icon(k?.program, 14, t.foreground);
    return h_flex().size_full().pl(12).pr(8).gap(8).items_center().bg(t.surface).border_b(1).border_color(t.border).text_size(12)
      .when(Boolean(pic), (el) => el.child(pic))
      .child(div().flex_none().px(5).h(17).rounded(4).bg(t.hover).flex().items_center()
        .font_family(settings().font_family ?? "JetBrains Mono").text_size(10.5).text_color(t.muted).child(terminal ?? ""))
      .child(div().flex_none().max_w(320).truncate().font_medium().text_color(t.foreground).child(floatRuns(k) ?? k?.program?.name ?? "shell"))
      .child(div().flex_1().min_w(0).truncate().text_color(t.dim).child(`floating over ${terminalName(agent, panes(), terms) ?? agent}`))
      .child(this.button(t, "own-row", "Give it its own row", false, (cx) => cx.spawn(() => ownRow(terminal, overlay))))
      .child(this.button(t, "hide", "Hide", true, () => closeOverlay(overlay)));
  }
}
