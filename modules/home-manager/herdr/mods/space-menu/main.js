// A space's menus, which space-tree opens: the + on its row (New shell and New
// agent…) and its right-click menu, which adds Show all, Rename and Close. A
// new terminal starts in the folder of the one last on screen in the space.
// New agent… opens this mod's other popup: what to start and where, the
// folders in use in the space first, then the ones zoxide knows on its
// machine; a path can be typed. Props: { target: { id }, plus, away }, `away`
// saying why its machine can't start anything ("asleep"), or { pick: { id } }.

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import { run, props, closeOverlay, openOverlay, theme, keys, spaces, panes, terminals, knownAgents, exec, shared, setShared, settings } from "herdr";
import { folders, lastFolder, listed } from "./lib/folders.js";
import { later } from "./lib/later.js";
import { showAll } from "./lib/stage.js";

const ROW = 31;
// The agents each machine last reported, shown while knownAgents() asks again.
const KNOWN = "pane-menu.agents";
// Turns a typed folder (`~` allowed) into the whole path on its machine.
const RESOLVE = 'p=$1; case $p in "~") p=$HOME;; "~/"*) p="$HOME/${p#"~/"}";; esac; cd -- "$p" 2>/dev/null && pwd';

const shortcut = (name) => keys().find((b) => b.section === "global" && b.action === name)?.keys ?? "";
const labelsOf = (address) => terminals().find((k) => k.address === address)?.labels ?? null;

/** The popup's height in px for its items: 31 each, and the lines between. */
export const menuHeight = (plus) => (plus ? 2 * ROW + 10 : 5 * ROW + 10 + 18);

export default class SpaceMenu extends View {
  init(_props, cx) {
    this.at = 0;
    this.handle = cx.focus_handle();
    const id = props()?.pick?.id ?? props()?.target?.id;
    this.space = spaces().find((s) => s.id === id);
    if (!props()?.pick) return this.handle.focus();
    this.on = this.space?.machine ?? null;
    this.agents = (shared(KNOWN)?.[this.on ?? ""] ?? []).filter((a) => a.installed);
    this.kind = this.agents[0]?.key ?? "shell";
    this.recent = [];
    this.error = null;
    this.input = InputState.new({ value: "", placeholder: "Filter, or type a path" });
    this.input.on("change", (_e, cx) => { this.at = 0; this.error = null; cx.notify(); });
    this.input.on("submit", (_e, cx) => this.start(this.at, cx));
    this.input.focus();
    cx.spawn(async (cx) => {
      const [known, r] = await Promise.all([knownAgents({ on: this.on }).catch(() => null), exec("zoxide", ["query", "-l"], { on: this.on }).catch(() => null)]);
      if (known) {
        setShared(KNOWN, { ...shared(KNOWN), [this.on ?? ""]: known });
        this.agents = known.filter((a) => a.installed);
        if (this.kind === "shell" && !this.picked) this.kind = this.agents[0]?.key ?? "shell";
      }
      if (r?.code === 0) this.recent = r.stdout.split("\n").filter(Boolean);
      cx.notify();
    });
  }

  folder() {
    return lastFolder(this.space, panes(), labelsOf) ?? (this.space?.folder || null);
  }

  // An item is { label, icon, hint?, disabled?, act, sep? }.
  items() {
    const s = this.space, p = props() ?? {};
    if (!s) return [];
    const folder = this.folder(), away = p.away;
    const rows = panes().filter((x) => x.terminal && s.tabs?.some((c) => c.id === x.tab)).length;
    return [
      { label: "New shell", icon: "icons/shell.svg", hint: away ?? folder?.split("/").pop() ?? "", disabled: Boolean(away),
        act: () => run("tab.new", { space: s.id, ...(folder ? { folder } : {}) }) },
      { label: "New agent…", icon: "icons/claude.svg", picture: true, hint: away ?? "▸", disabled: Boolean(away),
        act: () => openOverlay({ mod: "space-menu", kind: "popup", width: 340, height: 430, props: { pick: { id: s.id } } }) },
      ...(p.plus ? [] : [
        { label: "Show all", icon: "mods/space-menu/grid.svg", hint: away ?? (rows > 1 ? String(rows) : "only one"), disabled: Boolean(away) || rows < 2, act: () => showAll(s.id) },
        { label: "Rename", icon: "mods/workspace-chrome/square-pen.svg", sep: true, hint: shortcut("space.rename"), act: () => run("space.rename", { id: s.id }) },
        { label: "Close", icon: "mods/workspace-chrome/x.svg", sep: true, hint: shortcut("space.close"), act: () => run("space.close", { id: s.id }) },
      ]),
    ];
  }

  choose(i) {
    const it = this.items()[i];
    if (!it || it.disabled) return;
    closeOverlay(props()?.overlay);
    it.act();
  }

  // --- New agent… ---

  groups() {
    return listed({ here: folders(this.space, panes(), labelsOf), recent: this.recent, typed: this.input.value().trim() });
  }

  // Starts what is picked in the `i`th folder listed. A typed path is looked
  // up on the space's machine first; one that isn't there keeps the popup open.
  start(i, cx) {
    const pick = this.groups().flatMap((g) => g.rows)[i];
    if (!pick || this.starting) return;
    this.starting = true;
    cx.spawn(async (cx) => {
      let folder = pick.path;
      if (pick.typed) {
        const r = await exec("sh", ["-c", RESOLVE, "sh", folder], { on: this.on }).catch(() => null);
        folder = r?.code === 0 ? r.stdout.trim() : null;
      }
      this.starting = false;
      if (!folder) {
        this.error = "No such folder";
        return cx.notify();
      }
      const agent = this.agents.find((a) => a.key === this.kind);
      if (agent) later("startAgent", this.space.id, folder, agent.run, agent.name);
      else run("tab.new", { space: this.space.id, folder });
      closeOverlay(props()?.overlay);
    });
  }

  renderPick(t) {
    const mono = settings().font_family ?? "JetBrains Mono";
    const groups = this.groups();
    const kinds = [...this.agents.map((a) => ({ key: a.key, name: a.name, pic: a.tint ? svg(a.icon).size(13).flex_none().text_color(t.foreground) : image(a.icon).size(13).flex_none() })),
      { key: "shell", name: "Shell", pic: svg("icons/shell.svg").size(13).flex_none().text_color(t.muted) }];
    let n = -1;
    return v_flex().id("space-menu").track_focus(this.handle).w_full().min_h(0).p(5).bg(t.popover).text_size(12.8)
      .on_key_down((e, cx) => {
        const count = groups.reduce((c, g) => c + g.rows.length, 0);
        if (e.key === "escape") closeOverlay(props().overlay);
        else if ((e.key === "down" || e.key === "up") && count) {
          this.at = (this.at + (e.key === "down" ? 1 : count - 1)) % count;
          cx.stop_propagation();
        } else return;
        cx.notify();
      })
      .child(div().px(8).pt(7).pb(9).text_size(13).font_semibold().text_color(t.foreground).child(`New in ${this.space?.name ?? ""}`))
      .child(h_flex().px(3).pb(8).gap(4).flex_wrap().children(kinds.map((k) => h_flex().id(`kind-${k.key}`).h(28).px(10).gap(6).items_center().rounded(7).text_size(12).cursor_pointer()
        .when(k.key === this.kind, (el) => el.bg(t.selected).text_color(t.foreground))
        .when(k.key !== this.kind, (el) => el.text_color(t.muted).hover((s) => s.bg(t.hover)))
        .on_click((_e, cx) => { this.kind = k.key; this.picked = true; this.input.focus(); cx.notify(); })
        .child(k.pic).child(k.name))))
      .child(h_flex().h(32).mx(3).mb(4).px(10).items_center().rounded(8).border_1().border_color(this.error ? t.blocked : t.accent).bg(t.background)
        .child(Input.new(this.input).flex_1().min_w(0).font_family(mono).text_size(12).text_color(t.foreground)))
      .when(Boolean(this.error), (el) => el.child(div().px(8).pb(4).text_size(11.5).text_color(t.blocked).child(this.error)))
      .child(v_flex().id("folders").max_h(280).overflow_y_scrollbar().children(groups.flatMap((g) => [
        div().px(8).pt(7).pb(3).text_size(11).text_color(t.dim).child(g.name),
        ...g.rows.map((r) => {
          const i = ++n;
          return h_flex().id(`folder-${i}`).h(ROW).px(8).gap(9).rounded(7).items_center().cursor_pointer()
            .when(i === this.at, (el) => el.bg(t.selected)).hover((s) => s.bg(t.hover))
            .on_click((_e, cx) => this.start(i, cx))
            .child(svg("mods/workspace-chrome/folder.svg").size(14).flex_none().text_color(t.muted))
            .child(div().flex_1().min_w(0).truncate().font_family(mono).text_size(12).text_color(t.foreground).child(r.name))
            .child(div().flex_none().text_size(11).text_color(t.dim).child(r.hint ?? ""));
        }),
      ])));
  }

  render(cx) {
    const t = theme();
    if (props()?.pick) return this.renderPick(t);
    const list = this.items();
    return v_flex()
      .id("space-menu")
      .track_focus(this.handle)
      .w_full()
      .min_h(0)
      .p(5)
      .bg(t.popover)
      .text_size(12.8)
      .on_key_down((e, cx) => {
        if (!list.length) return;
        if (e.key === "down") this.at = (this.at + 1) % list.length;
        else if (e.key === "up") this.at = (this.at + list.length - 1) % list.length;
        else if (e.key === "enter" || (e.key === "right" && list[this.at]?.hint === "▸")) this.choose(this.at);
        else if (e.key === "escape") closeOverlay(props().overlay);
        else return;
        cx.notify();
      })
      .children(list.map((it, i) => v_flex()
        .when(Boolean(it.sep) && i > 0, (el) => el.child(div().mx(7).my(4).h(1).bg(t.border)))
        .child(h_flex().id(`sm-${i}`).h(ROW).px(8).gap(9).rounded(7).items_center()
          .text_color(it.disabled ? t.dim : t.foreground)
          .when(i === this.at && !it.disabled, (el) => el.bg(t.selected))
          .when(!it.disabled, (el) => el.hover((s) => s.bg(t.hover)).on_click(() => this.choose(i)))
          .child(it.picture ? image(it.icon).size(14).flex_none() : svg(it.icon).size(14).flex_none().text_color(it.disabled ? t.dim : t.muted))
          .child(div().flex_1().min_w(0).truncate().child(it.label))
          .child(div().flex_none().max_w(120).truncate().text_size(11).text_color(t.dim).child(it.hint ?? "")))));
  }
}
