// A pane's header, for layouts that frame their panes:
//   { "tab": "active", "pane": { "header": { "content": { "mod": "pane-header" } } } }
// Shows the program's icon (the app's program table), the terminal's address,
// the agent's name (lib/name.js) or the terminal's title, the branch label of
// where the pane works (lib/placegit.js; none outside git), that folder (for
// Claude Code, the one it reports: lib/place.js paneCwd), and the
// agent's status; a button closes it. While a sub-agent is shown in this pane
// (lib/stage.js), all of it is the sub-agent's.
// Props from the app: { pane, terminal }. Click: focus the pane.
// A Claude Code pane also gets the keep-cache-warm switch (lib/warm.js).
// Derived from Herdr's shipped `pane` mod: an agent (Claude Code, Codex,
// opencode) older than the one installed on its machine gets an OUTDATED badge
// and a button that restarts it on the new version, resuming the same session.

import { View, div, svg } from "gpui-kit";
import { h_flex } from "gpui-base";
import { agents, panes, terminals, props, run, theme, home, settings } from "herdr";
import { APPS, agentVersion, restartAgent } from "./lib/agents.js";
import { icon, warmSwitch, branchLabel } from "./lib/ui.js";
import { warmth, branch } from "./lib/warm.js";
import { kidName, paneName } from "./lib/name.js";
import { closeTerminal, kidStatus } from "./lib/end.js";
import { onScreen, shownIn } from "./lib/stage.js";
import { badge } from "./lib/place.js";
import { Watch, known, places } from "./lib/placegit.js";

function folder(cwd) {
  if (!cwd) return "";
  const h = home();
  return cwd === h ? "~" : cwd.startsWith(h + "/") ? "~" + cwd.slice(h.length) : cwd;
}

export default class Pane extends View {
  init(_props, cx) {
    this.hovered = false;
    // The switch counts the cache down in minutes.
    cx.timer.every(30000, (cx) => cx.notify());
    this.watch = new Watch();
    cx.timer.every(1000, (cx) => {
      const p = this.me();
      if (!p) return;
      const busy = Boolean(p.terminal) && (p.status === "working" || !(p.program?.shell || p.program?.agent));
      this.watch.tick(cx, places(p), busy);
    });
  }

  // What this pane shows, as a panes() entry; `kid` when it is a sub-agent's
  // terminal in place of the pane's own.
  me() {
    const p = panes().find((x) => x.pane === props()?.pane);
    onScreen();
    const kid = p && shownIn(p.pane), k = kid && terminals().find((x) => x.address === kid);
    if (!k) return p;
    return { pane: p.pane, terminal: kid, kid: true, app: k.report?.app ?? null, program: k.program, title: k.title, name: null, cwd: k.cwd,
      status: kidStatus(k, new Map(agents().map((a) => [a.address, a.status]))) };
  }

  // Always laid out, so what sits left of the buttons keeps its place; unseen
  // and inert until the header is hovered.
  button(t, id, icon, act) {
    return div()
      .id(id)
      .p(3)
      .rounded(4)
      .text_color(t.dim)
      .when(!this.hovered, (el) => el.opacity(0))
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        if (this.hovered) act();
      })
      .child(svg(`mods/pane/${icon}.svg`).size(14));
  }

  render(cx) {
    const t = theme();
    const p = this.me();
    if (!p) return div();
    const pic = icon(p.program, 14, t.dim);
    const st = p.status;
    const pane = p.pane;
    const self = p.terminal ? terminals().find((k) => k.address === p.terminal) : null;
    const name = p.kid ? kidName(self) : paneName(p, self);
    const term = APPS[p.app] ? self : null;
    const { app, running, latest, outdated, session } = agentVersion(p.app, p.terminal, term?.labels, cx);
    const busy = st === "working" || st === "blocked";
    const warm = p.app === "claude-code" && term ? warmth(term.labels, st, Date.now(), branch(terminals(), p.terminal)) : null;
    const { here } = places(p);
    const b = badge(known(here));
    return h_flex()
      .id(`pane-head-${pane}`)
      .size_full()
      .px(10)
      .gap(8)
      .items_center()
      .bg(t.background)
      .border_b(1)
      .border_color(t.border)
      .text_size(12)
      .on_hover((hovered, cx) => { this.hovered = hovered; cx.notify(); })
      .on_click(() => run("pane.focus", { pane }))
      .when(Boolean(pic), (el) => el.child(pic))
      .when(Boolean(p.terminal), (el) => el.child(div().flex_none().px(5).h(17).rounded(4).bg(t.hover).flex().items_center()
        .font_family(settings().font_family ?? "JetBrains Mono").text_size(10.5).text_color(t.muted).child(p.terminal)))
      .child(div().flex_none().truncate().max_w(260).font_medium().text_color(t.foreground).child(name))
      .when(outdated, (el) => el
        .child(div().id(`ph-old-${pane}`).flex_none().px(6).h(17).rounded(4).bg(t.ansi3 + "26").flex().items_center()
          .text_size(10).font_bold().text_color(t.ansi3).child("OUTDATED")
          .tooltip(`${app?.name} ${running} is running; ${latest} is installed.`))
        .when(Boolean(session), (el) => el.child(div().id(`ph-restart-${pane}`).flex_none().px(8).h(20).rounded(6)
          .border_1().border_color(t.ansi3 + "66").flex().items_center().text_size(11).font_semibold()
          .text_color(busy ? t.dim : t.ansi3)
          .when(!busy, (el) => el.cursor_pointer().hover((s) => s.bg(t.ansi3 + "1a"))
            .on_click((_e, cx) => { cx.stop_propagation(); restartAgent(p.terminal, app, session); }))
          .tooltip(busy ? "Wait until it's idle" : "Exit and resume this session on the installed version")
          .child(`Restart on ${latest}`))))
      .when(Boolean(b), (el) => el.child(branchLabel(t, `ph-branch-${pane}`, b)))
      // The folder gives way first, before the name and the branch label.
      .child(div().id(`ph-dir-${pane}`).flex_1().min_w(0).flex_shrink(20).truncate().text_color(t.dim).child(folder(here?.cwd)))
      .when(Boolean(warm), (el) => el.child(warmSwitch(t, `ph-warm-${pane}`, p.terminal, warm, this.hovered)))
      .when(st === "working", el => el.child(svg("mods/workspace-chrome/spinner.svg").size(12).flex_none().text_color(t.working).spin(900)))
      .when(st === "blocked", el => el.child(div().flex_none().px(6).h(18).flex().items_center().rounded(5).bg(t.blocked + "26").text_size(10.5).font_semibold().text_color(t.blocked).child("Needs you")))
      .when(st === "done", el => el.child(div().size(7).flex_none().rounded(4).bg(t.done)))
      .child(this.button(t, `ph-x-${pane}`, "close", () => (p.terminal ? closeTerminal(p.terminal) : run("pane.close", { pane }))));
  }
}
