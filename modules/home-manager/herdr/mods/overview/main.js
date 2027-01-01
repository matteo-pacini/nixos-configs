// Show all: one space's terminals as cards, in place of the terminal on screen
// (the layout's `stage` stack, lib/stage.js). A card has the terminal's name
// and state, where it works, what it asks when it needs you, else its last
// lines. They are text, read now and then: no terminal is drawn here, so none
// is resized. A click shows that terminal alone; a right-click opens the menu of
// its row in the tree. Another terminal coming on
// screen underneath (a key, a click in the tree) puts the cards away.

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { agents, hc, panes, settings, spaces, terminals, theme } from "herdr";
import { spaceColor, icon, stateMark } from "./lib/ui.js";
import { paneName } from "./lib/name.js";
import { folderName, badge } from "./lib/place.js";
import { known, look, places } from "./lib/placegit.js";
import { agentVersion } from "./lib/agents.js";
import { openAgentMenu, openShellMenu } from "./lib/rowmenu.js";
import { allShown, show } from "./lib/stage.js";
import { tail } from "./lib/tail.js";

// How often the last lines are read again while the cards show.
const READ = 3000;
const LINES = 2;

export default class Overview extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.last = {}; // terminal -> its last lines
    this.space = null; // the space the cards were last drawn for
    this.under = null; // the terminal that was focused under them then
    cx.timer.every(250, (cx) => this.tick(cx));
    cx.timer.every(READ, (cx) => this.read(cx));
  }

  // The space's terminals with a row of their own: one a live terminal there
  // started is drawn under that one in the tree, and counted on its card.
  rows(space) {
    const tabs = new Map((space?.tabs ?? []).map((c, i) => [c.id, i]));
    const ps = panes().filter((p) => p.terminal && tabs.has(p.tab)).sort((a, b) => tabs.get(a.tab) - tabs.get(b.tab));
    const terms = terminals();
    const has = new Set(ps.map((p) => p.terminal));
    return ps.filter((p) => !has.has(terms.find((k) => k.address === p.terminal)?.parent));
  }

  focusedPane() {
    return panes().find((p) => p.focused)?.pane ?? null;
  }

  tick(cx) {
    const id = allShown();
    if (id !== this.space) {
      this.space = id;
      this.under = id ? this.focusedPane() : null;
      if (id) {
        // The cards take the keyboard, so nothing typed goes to a terminal unseen.
        this.handle.focus();
        this.read(cx);
      }
      return cx.notify();
    }
    const now = id && this.focusedPane();
    if (now && this.under && now !== this.under) show(panes().find((p) => p.pane === now).terminal);
    else if (now) this.under = now;
  }

  read(cx) {
    const space = spaces().find((s) => s.id === allShown());
    if (!space) return;
    for (const p of this.rows(space)) {
      const { here } = places(p);
      cx.spawn(async (cx) => {
        if (here && known(here) === undefined) await look(here);
        const r = await hc(["read", p.terminal, "--lines", "40"]).catch(() => null);
        if (r?.code === 0) this.last[p.terminal] = tail(r.stdout, LINES, p.app === "claude-code");
        cx.notify();
      });
    }
  }

  // The menu the row of pane `p` has in the tree.
  menu(p, cx) {
    const a = agents().find((x) => x.address === p.terminal);
    const k = terminals().find((x) => x.address === p.terminal);
    const g = known(places(p).here);
    const git = g ? "repo" : g === null ? "none" : "unknown";
    if (!a) return openShellMenu(p, git);
    const { latest, outdated, session } = agentVersion(a.app, a.address, k?.labels, cx);
    openAgentMenu(a, k, git, outdated && session ? { app: a.app, latest, session } : null);
  }

  card(t, p, mono) {
    const terms = terminals();
    const k = terms.find((x) => x.address === p.terminal);
    const status = agents().find((a) => a.address === p.terminal)?.status ?? null;
    const { here } = places(p);
    const g = known(here) ?? null, b = badge(g);
    const where = [folderName(here?.cwd, g), b && (b.branch ?? `@${b.sha}`)].filter(Boolean).join(" · ");
    const edge = status === "blocked" || status === "done" ? t[status] + "66" : t.border;
    const under = terms.filter((x) => x.parent === p.terminal && x.state === "live").length;
    const pic = icon(p.program, 14, t.muted);
    return v_flex().id(`card-${p.pane}`).w(340).h(150).flex_none().px(14).py(12).gap(7).rounded(10).bg(t.background).border_1().border_color(edge).cursor_pointer()
      .hover((s) => s.border_color(t.accent))
      .on_click(() => show(p.terminal))
      .on_mouse_down("right", (_e, cx) => this.menu(p, cx))
      .child(h_flex().h(20).gap(8).items_center().min_w(0)
        .when(Boolean(pic), (el) => el.child(pic))
        .child(div().flex_1().min_w(0).truncate().text_size(14).font_semibold().text_color(t.foreground).child(paneName(p, k)))
        .child(stateMark(t, status)))
      .child(div().truncate().font_family(mono).text_size(12).text_color(t.muted).child(where))
      .when(status === "blocked", (el) => el.child(div().px(9).py(5).rounded(7).bg(t.blocked + "14").truncate().text_size(12).font_medium().text_color(t.blocked)
        .child(k?.labels?.["agent.ask"] || "Needs you")))
      .child(div().flex_1())
      .when(status !== "blocked", (el) => el.children((this.last[p.terminal] ?? []).map((l) => div().truncate().font_family(mono).text_size(11.5).text_color(t.muted).child(l))))
      .when(under > 0, (el) => el.child(div().text_size(11.5).text_color(t.dim).child(`${under} under it`)));
  }

  render() {
    const t = theme();
    const space = spaces().find((s) => s.id === allShown());
    const rows = this.rows(space);
    const mono = settings().font_family ?? "JetBrains Mono";
    return v_flex().id("overview").size_full().min_h(0).track_focus(this.handle).bg(t.canvas).px(14).py(12).gap(12)
      .when(Boolean(space), (el) => el
        .child(h_flex().flex_none().h(28).gap(9).items_center()
          .child(h_flex().size(18).flex_none().rounded(5).bg(spaceColor(space.id, t)).items_center().justify_center().text_size(10.5).font_bold().text_color("#ffffff")
            .child([...space.name][0]?.toUpperCase() ?? "?"))
          .child(div().text_size(15).font_semibold().text_color(t.foreground).child(space.name))
          .child(div().text_size(13).text_color(t.muted).child(`${rows.length} terminal${rows.length === 1 ? "" : "s"}`)))
        .child(h_flex().id("cards").flex_1().min_h(0).items_start().content_start().flex_wrap().gap(10).overflow_y_scrollbar()
          .children(rows.map((p) => this.card(t, p, mono)))));
  }
}
