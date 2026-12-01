// The sidebar: machines, their folders, the spaces in each and the agents in
// each space, as one tree (lib/tree.js decides its shape).
// - A machine is a header with its device tile, OS and connection state.
// - A folder is a repo on that machine: its checkouts hang under it, the main
//   one first. A space outside git, or a repo with one space open, is a single
//   row that is the space itself.
// - A checkout row is a space, called by its branch.
// - An agent is one line under its space, boxed where it stands when it needs
//   you (with what it asks) or has finished; its sub-agents hang under it, and
//   a click opens one in its own peek dialog (the agent-peek mod).
// Click a space to show it, an agent to focus it, a machine or folder to fold
// it; right-click for a menu; drag a folder within its machine, a worktree
// within its folder. The header counts the agents that need you or are done;
// a click goes to the next one.
// The same mod draws its own overlays, by props: the agent menu ({ menu }),
// a sub-agent's menu ({ menu, sub }), the folder menu ({ folder }), the Rename
// agent dialog ({ rename }) and the dialog that quits or closes an agent
// ({ end }, also opened by pane-menu).
// Derived from herdr-app's shipped `spaces` and `agents` mods.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex, InputState, Input, ScrollHandle } from "gpui-base";
import { spaces, machines, panes, agents, terminals, focused, run, openOverlay, closeOverlay, hc, theme, shared, setShared, setAgentOrder, settings, watchFolder, window, layout, notify, props } from "herdr";
import { icon, find, narrow } from "./lib/ui.js";
import { copy } from "./lib/context.js";
import { HOMES, paneCwd, place, placeKey, badge, elsewhere } from "./lib/place.js";
import { HOSTS, SELF } from "./lib/hosts.js";
import { gitInfo, plain } from "./lib/git.js";
import { APPS, agentVersion, restartAgent, endAgent } from "./lib/agents.js";
import { endPlan, endHeight, parseSubagents, quitHint, kidStatus } from "./lib/end.js";
import { KEEP, newWarmFailures } from "./lib/warm.js";
import { NAME, AUTO_TITLE, agentName, isClaude, renameValue, renameLabels, openRename } from "./lib/name.js";
import { top, folders, label, drop, accepts, next } from "./lib/tree.js";

// A machine missing from HOSTS (lib/hosts.js, the SSH mesh by the lower-case
// name hc uses) is drawn as a server with no OS.
const hostOf = (name) => HOSTS[name?.toLowerCase()] ?? { label: name, device: "server", os: null };

const base = (path) => path.replace(/\/+$/, "").split("/").pop();
// Changes made outside Herdr (an editor's save, a commit in another app): looked
// for this often, in repos the list shows, while the window is in front.
const FALLBACK = 60000;

// What a stored color name looks like on an avatar: one strong color per hue,
// light and dark alike.
const MARK = { ansi6: "#22a99a", ansi3: "#e3814f", ansi4: "#5b8def", ansi5: "#8b7cf6", ansi2: "#3fae6a", ansi1: "#d9649a" };
const ORANGE = MARK.ansi3;
// An idle agent counts as cache expiring with less than this much prompt cache
// left and at least EXPIRING_CTX % of its context filled: letting the cache go
// cold would mean paying for that context again.
const EXPIRING_MS = 5 * 60000;
const EXPIRING_CTX = 20;
function cacheExpiring(status, labels, now) {
  if (status !== "idle") return false;
  const pct = parseInt(labels?.["agent.ctx"], 10);
  const left = parseInt(labels?.["agent.cache_until"], 10) * 1000 - now;
  return pct >= EXPIRING_CTX && left > 0 && left < EXPIRING_MS;
}

function duration(ms) {
  const m = Math.floor(ms / 60000);
  if (m < 1) return "<1m";
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h}h` : `${Math.floor(h / 24)}d`;
}

function toggleSidebar() {
  const width = find(layout(), "sidebar")?.size?.px;
  if (!narrow()) setShared("sidebar.width", width);
  // Other mods may still read the flag rather than the width.
  setShared("sidebar.collapsed", !narrow());
  run("layout.resize", { id: "sidebar", px: narrow() ? (shared("sidebar.width") ?? 268) : window()?.platform === "macos" ? 76 : 44 });
}

// Types `text` and Enter into an agent's terminal (`machine/t7` for a remote one).
async function sendTo(address, text) {
  const r = await hc(["send", address, text]);
  if (r.code !== 0) notify({ title: `Couldn't send ${text}`, body: r.stderr || r.stdout, level: "error" });
}

// The agent menu's items; `p` is the popup's props. The slash commands are
// Claude-only, and off while the agent waits on a prompt: the Enter after the
// command would answer that prompt instead.
function agentItems(p) {
  const slash = (label, icon, command) =>
    ({ label, icon, disabled: p.blocked, hint: p.blocked ? "needs you" : command, act: () => sendTo(p.menu, command) });
  return [
    { label: "Rename", icon: "square-pen", act: () => openRename(p.menu, p.value ?? "", p.claude) },
    ...(p.claude ? [slash("Clear", "terminal", "/clear"), slash("Compact", "layers", "/compact")] : []),
    ...(p.restart ? [{ label: `Restart on ${p.restart.latest}`, icon: "terminal", disabled: p.busy, hint: p.busy ? "wait for idle" : "resume",
      act: () => restartAgent(p.menu, APPS[p.restart.app], p.restart.session) }] : []),
    ...endItems(p, true),
  ];
}

// Quit (an app in APPS only; off while it waits on a prompt, which the Enter
// after the quit would answer) and Close; `sep`: a line above the first.
// `ends`: the item ends the agent, so a menu that starts with one opens with
// nothing selected.
function endItems(p, sep) {
  const quit = Boolean(APPS[p.app]);
  return [
    ...(quit ? [{ label: "Quit", icon: "mods/space-tree/log-out.svg", sep, ends: true, disabled: p.blocked, hint: p.blocked ? "needs you" : quitHint(p.app),
      act: () => openEnd("quit", p.menu) }] : []),
    { label: "Close", icon: "x", sep: sep && !quit, ends: true, act: () => openEnd("close", p.menu) },
  ];
}

// endPlan's answer, or for an agent already gone what the dialog's gone state
// needs.
function planFor(verb, address) {
  return endPlan({ verb, address, agents: agents(), terms: terminals() }) ?? { ask: true, name: address, app: "", addr: address,
    machine: address.includes("/") ? address.split("/")[0] : "this computer", lines: [], kids: [], inner: [] };
}

// Opens the dialog that quits or closes the agent at `address` (`verb`
// "quit" or "close"). It asks first when endPlan says so; otherwise it runs
// at once, shown running, and closes itself when done.
function openEnd(verb, address) {
  const plan = planFor(verb, address);
  openOverlay({ mod: "space-tree", kind: "dialog", width: 420, height: endHeight(plan), props: { end: { verb, address, start: !plan.ask } } });
}

// The folder menu's items; `f` is { space (one of the repo's), machine, root
// (the main checkout, null for a bare repo), place (where that space is) }.
function folderItems(f) {
  const worktree = (label, action, size) => ({ label, icon: "git-branch",
    act: () => openOverlay({ mod: "worktree", kind: "dialog", ...size, props: { space: f.space, action, folder: f.place } }) });
  return [
    worktree("New worktree", "new", { width: 440, height: 260 }),
    worktree("Open worktree", "open", { width: 560, height: 480 }),
    { label: "New space here", icon: "plus", disabled: !f.root, hint: f.root ? "" : "bare repo",
      act: () => run("space.new", { machine: f.machine ?? "", folder: f.root }) },
  ];
}

const menuItems = (p) => (p.folder ? folderItems(p.folder) : p.sub ? endItems(p, false) : agentItems(p));
// A popup is as tall as its items, and the lines between them.
const menuHeight = (list) => list.length * 31 + 10 + 9 * list.filter((it, i) => it.sep && i > 0).length;

// A sub-agent opens in a dialog of its own, the agent-peek bar over its
// terminal, rather than in Herdr's peek, whose bar a layout can't replace and
// so can't carry the keep-cache-warm switch. A dialog, as Herdr's peek is: it
// dims the window behind it and a click beside it closes it. It doesn't take
// the keyboard until its terminal is clicked: pane.focus finds only the
// layout's own blocks.
function peekAgent(address) {
  openOverlay({
    kind: "dialog", width: 820, height: 520,
    layout: { type: "column", children: [
      { type: "block", size: { px: 30 }, content: { mod: "agent-peek", props: { terminal: address } } },
      { type: "block", content: { terminal: address } },
    ] },
  });
}

export default class Tree extends View {
  init(_props, cx) {
    if (props()?.end) return this.initEnd(cx);
    if (props()?.rename) return this.initRename();
    if (props()?.menu || props()?.folder) return this.initMenu(cx);
    this.git = {}; // placeKey() -> lib/git.js info, null: not a repo
    this.checked = {}; // placeKey() -> when it was last looked at
    this.unsure = new Set(); // placeKey()s git couldn't answer for (a machine away)
    this.pending = new Set(); // placeKey()s to look at next
    this.busy = {}; // pane -> an agent working or a program in front of its shell
    this.ready = {}; // machine -> its layout was readable at the last look
    this.at = {}; // space -> its where() at the last look
    this.watching = new Set(); // local repos' git folders
    // Spaces made while this runs wait (at most a moment) for their git, so a
    // worktree appears under its repo instead of jumping there.
    this.shown = new Set(spaces().map((s) => s.id));
    this.born = {};
    this.pressed = null; // the row a drag started on
    this.over = null; // the row it would drop on
    this.hovered = null;
    this.menuOf = null; // the agent whose row was right-clicked, while the pointer is still on it
    this.machines = [];
    this.folded = new Set(JSON.parse(localStorage.getItem("machines.folded") ?? "[]"));
    // Folded folders (by their key) and agents whose sub-agents are folded (`ag-<address>`).
    this.closed = new Set(JSON.parse(localStorage.getItem("folded") ?? "[]"));
    // Each agent's last state and when it changed (ms), kept across restarts.
    this.changed = JSON.parse(localStorage.getItem("changed") ?? "{}");
    // Keep-warm failures already shown as a notification, by terminal.
    this.warned = JSON.parse(localStorage.getItem("warned") ?? "{}");
    this.scroll = ScrollHandle.new();
    this.reveal = null; // the agent to scroll to at the next render
    this.refreshMachines(cx);
    cx.timer.every(15000, cx => this.refreshMachines(cx));
    // Names this computer's card: hc has no name for the local machine.
    this.local = SELF;
    // `git status` walks the whole tree, on another machine a process there:
    // only when its answer could have changed (see `due`).
    cx.timer.every(250, (cx) => this.checkNew(cx));
    // Ages and cache times count in minutes.
    cx.timer.every(30000, (cx) => cx.notify());
  }

  // --- Overlays ---

  initRename() {
    const value = props().value ?? "";
    this.input = InputState.new({ value });
    if (value) this.input.set_selected_range({ start: 0, end: value.length });
    this.input.on("submit", () => this.saveName());
    this.input.focus();
  }

  async saveName() {
    const p = props();
    const labels = renameLabels(this.input.value(), agents().find((a) => a.address === p.rename),
      terminals().find((k) => k.address === p.rename));
    closeOverlay(p.overlay);
    const r = await hc(["label", p.rename, ...labels]);
    if (r.code !== 0) notify({ title: "Couldn't rename agent", body: r.stderr || r.stdout, level: "error" });
  }

  renameDialog(t) {
    const p = props();
    const button = (id, text, primary, action) => h_flex().id(id).h(32).px(14).items_center().rounded(8)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium().cursor_pointer()
      .hover((s) => s.opacity(0.88)).on_click(action).child(text);
    return v_flex().w_full().min_h(0).p(18).bg(t.popover).text_color(t.foreground)
      .on_key_down((e, cx) => { if (e.key === "escape") { closeOverlay(p.overlay); cx.stop_propagation(); } })
      .child(div().text_size(15).font_semibold().child("Rename agent"))
      .child(div().pt(16).pb(7).text_size(11.5).text_color(t.dim).child("Name"))
      .child(Input.new(this.input).h(36).px(10).rounded(9).border_1().border_color(t.accent).bg(t.background).text_size(12.8).text_color(t.foreground))
      .child(div().pt(6).text_size(11.5).text_color(t.dim).child(p.claude
        ? "Claude Code takes the name at your next message. Empty leaves the session's name as it is."
        : "Empty goes back to the agent's own title."))
      .child(h_flex().pt(20).gap(8).justify_end()
        .child(button("rn-cancel", "Cancel", false, () => closeOverlay(p.overlay)))
        .child(button("rn-save", "Save", true, () => this.saveName())));
  }

  // `restart`: { app, latest, session } when this agent is older than the installed one.
  agentMenu(a, restart = null) {
    const p = { menu: a.address, value: renameValue(a, this.terms.get(a.address)), claude: isClaude(a), blocked: a.status === "blocked",
      restart, busy: a.status === "blocked" || a.status === "working", app: a.app };
    openOverlay({ mod: "space-tree", kind: "popup", width: 220, height: menuHeight(menuItems(p)), props: p });
  }

  // A sub-agent's menu: Quit and Close.
  subMenu(k) {
    const p = { menu: k.address, sub: true, app: k.report?.app, blocked: kidStatus(k, this.listed) === "blocked" };
    openOverlay({ mod: "space-tree", kind: "popup", width: 200, height: menuHeight(menuItems(p)), props: p });
  }

  folderMenu(f) {
    const common = JSON.parse(f.key)[1];
    const p = { folder: { space: f.rows[0].w.id, machine: f.machine, root: common.endsWith("/.git") ? common.slice(0, -5) : null,
      place: this.placeOf(f.rows[0].w, this.ps) } };
    openOverlay({ mod: "space-tree", kind: "popup", width: 200, height: menuHeight(menuItems(p)), props: p });
  }

  spaceMenu(w) {
    // A popup is as tall as its items; height is only the most.
    openOverlay({ mod: "space-menu", kind: "popup", width: 300, height: 280, props: { tab: "space", target: { id: w.id } } });
  }

  initMenu(cx) {
    // -1: nothing selected, so Enter can't end an agent the moment its menu opens.
    this.at = menuItems(props())[0]?.ends ? -1 : 0;
    this.handle = cx.focus_handle();
    this.handle.focus();
  }

  chooseMenu(i) {
    const p = props(), it = menuItems(p)[i];
    if (!it || it.disabled) return;
    closeOverlay(p.overlay);
    it.act();
  }

  // A popup at the pointer drawn like the shipped `menu` mod.
  menuPopup(t) {
    const p = props(), list = menuItems(p);
    return v_flex().id("tree-menu").track_focus(this.handle).w_full().min_h(0).p(5).bg(t.popover).text_size(12.8)
      .on_key_down((e, cx) => {
        if (e.key === "down") this.at = (this.at + 1) % list.length;
        else if (e.key === "up") this.at = (this.at <= 0 ? list.length : this.at) - 1;
        else if (e.key === "enter") this.chooseMenu(this.at);
        else if (e.key === "escape") closeOverlay(p.overlay);
        else return;
        cx.notify();
      })
      .children(list.map((it, i) => v_flex()
        .when(Boolean(it.sep) && i > 0, (el) => el.child(div().mx(7).my(4).h(1).bg(t.border)))
        .child(h_flex().id(`tm-${i}`).h(31).px(8).gap(9).rounded(7).items_center()
          .text_color(it.disabled ? t.dim : t.foreground)
          .when(i === this.at && !it.disabled, (el) => el.bg(t.selected))
          .when(!it.disabled, (el) => el.hover((s) => s.bg(t.hover)).on_click(() => this.chooseMenu(i)))
          .child(svg(it.icon.includes("/") ? it.icon : `mods/workspace-chrome/${it.icon}.svg`).size(14).flex_none().text_color(it.disabled ? t.dim : t.muted))
          .child(div().flex_1().child(it.label))
          .when(Boolean(it.hint), (el) => el.child(div().text_size(11).text_color(t.dim).child(it.hint))))));
  }

  // --- The quit or close dialog ---

  initEnd(cx) {
    const e = props().end;
    this.handle = cx.focus_handle();
    this.handle.focus();
    this.plan = planFor(e.verb, e.address);
    this.terms = new Map(terminals().map((k) => [k.address, k]));
    this.working = agents().find((a) => a.address === e.address)?.status === "working";
    this.phase = this.endGone() ? "gone" : "confirm"; // confirm, running, stuck (didn't quit), gone, failed
    if (this.phase === "confirm" && e.start) this.endRun(e.verb, cx);
  }

  // The agent (or, for Close pane, the pane) isn't there any more.
  endGone() {
    const e = props().end;
    return e.verb === "pane"
      ? !panes().some((p) => p.pane === e.pane)
      : !terminals().some((k) => k.address === e.address && k.state === "live");
  }

  // The dialog owns the job: closing it would end the task, so it closes
  // itself only once the job is done.
  endRun(verb, cx) {
    const e = props().end;
    if (this.endGone()) {
      this.phase = "gone";
      return cx.notify();
    }
    this.phase = "running";
    this.verb = verb;
    cx.notify();
    cx.spawn(async (cx) => {
      try {
        if (verb === "pane") run("pane.close", { pane: e.pane });
        else await endAgent(e.address, verb);
        closeOverlay(props().overlay);
      } catch (err) {
        this.phase = err.message === "gone" ? "gone" : err.code === "timeout" ? "stuck" : "failed";
        this.error = err.message;
        cx.notify();
      }
    });
  }

  endPrimary(cx) {
    if (this.phase === "confirm") this.endRun(props().end.verb, cx);
    else if (this.phase === "stuck") this.endRun("close", cx);
  }

  // What the dialog says in its present phase: { title, lines, primary }.
  endState() {
    const p = this.plan, name = p.name;
    const n = p.kids.length;
    const line = (text, tone) => ({ text, tone });
    switch (this.phase) {
      case "running": return { title: p.title, lines: [line(this.verb === "quit"
        ? (this.working ? "Stopping its turn, then quitting…" : `Quitting ${name}…`)
        : `Ending ${name}${n ? ` and ${n} sub-agent${n === 1 ? "" : "s"}` : ""}…`, "muted")] };
      case "stuck": return { title: `${name} didn’t quit`, primary: "Close",
        lines: [line("It was still running after 30 s.", "blocked"), line("Close ends its terminal instead.", "muted")] };
      case "gone": return { title: `${name} has ended`, lines: [line("It ended while this was open. Nothing to do.", "muted")] };
      case "failed": return this.verb === "quit"
        ? { title: `Couldn’t quit ${name}`, lines: [line(this.error, "blocked")] }
        : { title: `Couldn’t close ${name}`, lines: [line(this.error, "blocked"), line("Nothing changed.", "muted")] };
      default: return { title: p.title, lines: p.lines, primary: p.primary, kids: p.kids, inner: p.inner };
    }
  }

  endDialog(t) {
    const p = this.plan, s = this.endState();
    const running = this.phase === "running";
    const ended = this.phase === "gone" || this.phase === "failed";
    const tone = { caution: t.ansi3, blocked: t.blocked, muted: t.muted };
    const close = () => closeOverlay(props().overlay);
    const button = (id, text, primary, off, act) => h_flex().id(id).h(32).px(14).items_center().rounded(8)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(off ? t.dim : primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium()
      .when(!off, (el) => el.cursor_pointer().hover((s) => s.opacity(0.88)).on_click(act))
      .child(text);
    const box = (id, head, rows, dashed) => v_flex().id(id).gap(4)
      .child(div().text_size(11.5).text_color(t.dim).child(head))
      .child(v_flex().px(8).py(4).rounded(7).bg(t.background).border_1()
        .when(dashed, (el) => el.border_dashed().border_color(t.input))
        .when(!dashed, (el) => el.border_color(t.border))
        .children(rows));
    const kid = (k) => h_flex().h(24).pl(k.depth * 18).gap(8).items_center().text_size(12.5)
      .when(Boolean(this.terms?.get(k.address)?.program), (el) => el.child(icon(this.terms.get(k.address).program, 14, t.foreground)))
      .child(div().flex_1().min_w(0).truncate().text_color(k.status === "idle" ? t.muted : t.foreground).child(k.name))
      .when(Boolean(k.warm), (el) => el.child(svg("mods/pane-header/flame.svg").size(10).flex_none().text_color(t.ansi2)))
      .child(h_flex().w(14).flex_none().items_center().justify_center().child(this.status(t, k.status)));
    const inner = (k) => {
      // Pending and waiting (on its own background work) still run; only a
      // teammate between messages is idle.
      const status = k.status === "idle" ? "idle" : "working";
      return h_flex().h(24).gap(8).items_center().text_size(12.5)
        .child(svg("mods/space-tree/subagents.svg").size(12).flex_none().text_color(t.muted))
        .child(div().flex_1().min_w(0).truncate().text_color(status === "working" ? t.foreground : t.muted).child(k.description))
        .when(Boolean(k.type), (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(k.type)))
        .child(h_flex().w(14).flex_none().items_center().justify_center().child(this.status(t, status)));
    };
    // On one line, whole: at 420 wide, a 52-character "claude --resume <uuid>"
    // takes about 330 of the 344 px left beside the icon.
    const command = (id, text) => h_flex().id(id).px(9).py(7).gap(8).items_center().rounded(7).bg(t.background).border_1().border_color(t.border)
      .cursor_pointer().hover((s) => s.border_color(t.input))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        copy(text);
      })
      .tooltip(`Click: copy ${text}`)
      .child(div().flex_1().min_w(0).font_family(settings().font_family ?? "JetBrains Mono").text_size(10.5).text_color(t.foreground).child(text))
      .child(svg("mods/space-tree/copy.svg").size(12).flex_none().text_color(t.muted));
    const kids = s.kids ?? [], inside = s.inner ?? [];
    return v_flex().id("end").track_focus(this.handle).size_full().min_h(0).p(18).gap(14).bg(t.popover).text_size(13).text_color(t.foreground)
      .on_key_down((e, cx) => {
        if (e.key === "escape") { if (!running) close(); cx.stop_propagation(); }
        else if (e.key === "enter") this.endPrimary(cx);
      })
      .child(v_flex().gap(6)
        .child(div().id("end-title").text_size(15).font_semibold().child(s.title))
        .child(h_flex().gap(6).flex_wrap().items_center().text_size(12).text_color(t.muted)
          .when(Boolean(p.app), (el) => el.child(div().child(`${p.app} ·`)))
          .child(div().font_family(settings().font_family ?? "JetBrains Mono").text_size(10.5).child(p.addr))
          .child(div().child(`· ${p.machine}`))))
      .children(s.lines.map((l, i) => v_flex().id(`end-line-${i}`).gap(6).text_color(tone[l.tone] ?? t.foreground).child(div().child(l.text))
        .when(Boolean(l.cmd), (el) => el.child(command(`end-cmd-${i}`, l.cmd)))))
      .when(kids.length > 0, (el) => el.child(box("end-kids",
        kids.length === 1 ? "This sub-agent ends with it:" : `These ${kids.length} sub-agents end with it:`, kids.map(kid), false)))
      .when(inside.length > 0, (el) => el.child(box("end-inner",
        inside.length === 1 ? "Its own sub-agent inside Claude Code stops too:" : `Its ${inside.length} own sub-agents inside Claude Code stop too:`, inside.map(inner), true)))
      .child(div().flex_1())
      .child(h_flex().gap(8).items_center().justify_end()
        .child(div().flex_1().text_size(11.5).text_color(t.dim).child(running ? "can’t cancel now" : ""))
        .child(button("end-cancel", ended ? "Close" : "Cancel", false, running, close))
        .when(Boolean(s.primary), (el) => el.child(button("end-go", s.primary, true, false, (_e, cx) => this.endPrimary(cx)))));
  }

  // --- Git, per place ---

  checkNew(cx) {
    const now = Date.now();
    const sp = spaces();
    this.terms = new Map(terminals().map((k) => [k.address, k]));
    for (const s of sp) if (!this.shown.has(s.id)) this.born[s.id] ??= now;
    const due = this.due(now, sp, panes());
    if (due.size) this.refreshGit(due, cx);
    if (sp.some((s) => !this.shown.has(s.id))) cx.notify();
  }

  // Places whose git could have changed: new ones (a new space, a cd), where a
  // command or an agent's turn just ended (a checkout, a commit, edits), those on
  // a machine that is back, and repos in view whose fallback is due. Places are
  // the spaces' and their panes'.
  due(now, sp, ps) {
    // Moved there: what it knew of that place may be old.
    const at = {};
    for (const s of sp) at[s.id] = this.where(s, ps);
    const spaceOf = {};
    for (const s of sp) for (const t of s.tabs ?? []) spaceOf[t.id] = s;
    const paneAt = {};
    for (const p of ps) if (p.terminal && spaceOf[p.tab]) paneAt[p.pane] = this.paneKey(spaceOf[p.tab], p);
    const keys = new Set([...Object.values(at), ...Object.values(paneAt)].filter((k) => k && JSON.parse(k)[1]));
    const due = new Set([...keys].filter((k) => !(k in this.git)));
    for (const [id, k] of Object.entries(at)) if (this.at[id] && this.at[id] !== k && keys.has(k)) due.add(k);
    this.at = at;
    const busy = {};
    for (const p of ps) {
      if (!p.terminal || !spaceOf[p.tab]) continue;
      busy[p.pane] = p.status === "working" || !(p.program?.shell || p.program?.agent);
      if (this.busy[p.pane] && !busy[p.pane]) {
        for (const k of [at[spaceOf[p.tab].id], paneAt[p.pane]]) if (k) this.sameRepo(k, keys).forEach((k) => due.add(k));
      }
    }
    this.busy = busy;
    for (const m of machines()) {
      const ready = m.layout === "ready";
      if (ready && this.ready[m.name] === false) for (const k of keys) if (JSON.parse(k)[0] === m.name) due.add(k);
      this.ready[m.name] = ready;
    }
    if (window().active) {
      for (const k of keys) {
        const asks = this.git[k] || this.unsure.has(k);
        if (asks && !this.folded.has(JSON.parse(k)[0]) && now - (this.checked[k] ?? 0) > FALLBACK) due.add(k);
      }
    }
    return due;
  }

  // `key` and the other places in its repo (a commit there moves their ahead/behind).
  sameRepo(key, keys) {
    const repo = this.git[key]?.repo;
    return [key, ...(repo ? [...keys].filter((k) => this.git[k]?.repo === repo) : [])];
  }

  labelsOf(address) {
    return this.terms?.get(address)?.labels ?? null;
  }

  // A pinned folder is gone once git said for sure it isn't a repo; one never
  // looked at isn't.
  gone(on, folder) {
    const k = placeKey(on, folder);
    return this.git[k] === null && !this.unsure.has(k);
  }

  // Where space `s` is (lib/place.js place()), and the key its git is kept under.
  placeOf(s, ps) {
    return place(s, ps, shared(HOMES), (f) => this.gone(s.machine, f), (k) => this.labelsOf(k));
  }

  where(s, ps) {
    return placeKey(s.machine, this.placeOf(s, ps));
  }

  // The key pane `p` of space `s` keeps its git under; null when nothing says
  // where it works.
  paneKey(s, p) {
    const cwd = paneCwd(p, p.terminal ? this.labelsOf(p.terminal) : null);
    return cwd ? placeKey(s.machine, cwd) : null;
  }

  refreshMachines(cx) {
    cx.spawn(async cx => {
      try { const r = await hc(["machine", "ls", "--json"]); if (r.code === 0) this.machines = (JSON.parse(r.stdout).machines ?? []).filter((m) => !m.temporary); } catch {}
      cx.notify();
    });
  }

  // One look at a time, each place once however often it was asked for meanwhile.
  refreshGit(keys, cx) {
    for (const k of keys) this.pending.add(k);
    if (this.refreshing) return;
    this.refreshing = true;
    cx.spawn(async (cx) => {
      while (this.pending.size) {
        const keys = [...this.pending];
        this.pending.clear();
        for (const key of keys) await this.check(key, cx);
      }
      const used = new Set(Object.values(this.git).filter(Boolean).map((g) => JSON.parse(g.repo)).filter(([on]) => !on).map(([, repo]) => repo));
      for (const repo of this.watching) if (!used.has(repo)) this.watching.delete(repo);
      this.refreshing = false;
      cx.notify();
    });
  }

  // One place's git: branch, ahead/behind, its repo.
  async check(key, cx) {
    const [on, cwd] = JSON.parse(key);
    this.checked[key] = Date.now();
    this.unsure.delete(key);
    try {
      const r = await gitInfo(cwd, on);
      if (!r.info) {
        // Only git's own "no" is remembered as no repo; anything else is asked again.
        if (r.unsure) this.unsure.add(key);
        this.git[key] = null;
        return;
      }
      const info = r.info;
      this.git[key] = info;
      if (!on) this.watch(JSON.parse(info.repo)[1], cx);
    } catch {
      // Couldn't ask (the machine is away): keep what it showed, look again later.
      this.git[key] ??= null;
      this.unsure.add(key);
    }
  }

  watch(repo, cx) {
    if (this.watching.has(repo)) return;
    this.watching.add(repo);
    cx.spawn(async (cx) => {
      try {
        while (this.watching.has(repo)) {
          await watchFolder(repo);
          const mine = JSON.stringify([null, repo]);
          if (this.watching.has(repo)) this.refreshGit(Object.keys(this.git).filter((k) => this.git[k]?.repo === mine), cx);
        }
      } catch { this.watching.delete(repo); }
    });
  }

  // --- Agents ---

  // Stamps agents whose state changed. Done and idle count as one: looking at a
  // finished agent turns done into idle, and looking isn't the agent doing anything.
  track(list, now) {
    let dirty = false;
    for (const a of list) {
      const s = a.status === "done" ? "idle" : a.status;
      if (this.changed[a.address]?.s === s) continue;
      this.changed[a.address] = { s, at: now };
      dirty = true;
    }
    if (!dirty) return;
    const listed = new Set(list.map((a) => a.address));
    for (const [k, c] of Object.entries(this.changed)) if (!listed.has(k) && now - c.at > 30 * 86400000) delete this.changed[k];
    localStorage.setItem("changed", JSON.stringify(this.changed));
  }

  // Says once, per failure, that keeping an agent's cache warm gave up.
  warn(list, all) {
    const failed = newWarmFailures(all, this.warned);
    if (!failed.length) return;
    localStorage.setItem("warned", JSON.stringify(this.warned));
    for (const k of failed) {
      const name = agentName(list.find((a) => a.address === k.address) ?? { address: k.address }, k);
      notify({ title: `Couldn't keep ${name} warm`, body: "A refresh found its cache gone, or two got no answer.", level: "error" });
    }
  }

  // Live sub-agents of `addr`, depth first, each with the tree lines in front of it.
  subs(all, addr, lead = []) {
    const kids = all.filter((k) => k.parent === addr && k.state === "live");
    return kids.flatMap((k, i) => {
      const last = i === kids.length - 1;
      return [
        { t: k, lines: [...lead, last ? "└" : "├"] },
        ...this.subs(all, k.address, [...lead, last ? "" : "│"]),
      ];
    });
  }

  // Reads agents() and terminals() once for a render: `tops` (the agents with
  // a row of their own, in tab and pane order) and each one's urgency (its
  // own state or a sub-agent's, whichever is more urgent).
  readAgents(now) {
    const list = agents(), all = terminals();
    this.all = all;
    this.listed = new Map(list.map((a) => [a.address, a.status]));
    this.terms = new Map(all.map((k) => [k.address, k]));
    this.track(list, now);
    this.warn(list, all);
    this.urgency = new Map(list.map((a) => [a.address,
      top([a.status, ...this.subs(all, a.address).map((s) => kidStatus(s.t, this.listed))])]));
    // A live sub-agent of a listed agent is drawn under its parent only.
    this.tops = list.filter((a) => !(this.terms.get(a.address)?.state === "live" && this.listed.has(this.terms.get(a.address)?.parent)));
  }

  toggle(id, cx) {
    this.closed.has(id) ? this.closed.delete(id) : this.closed.add(id);
    localStorage.setItem("folded", JSON.stringify([...this.closed]));
    cx.notify();
  }

  // Focuses the next agent in `status` after the focused one, opening the
  // machine and folder it is in.
  goTo(status, cx) {
    const to = next(this.order.filter((o) => this.urgency.get(o.a.address) === status).map((o) => ({ ...o, focused: o.a.focused })));
    if (!to) return;
    if (this.folded.delete(to.machine)) localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
    if (this.closed.delete(to.folder)) localStorage.setItem("folded", JSON.stringify([...this.closed]));
    this.reveal = to.a.address;
    run("pane.focus", { pane: to.a.pane });
    cx.notify();
  }

  status(t, status) {
    if (status === "working") return svg("mods/workspace-chrome/spinner.svg").size(12).mx(1).flex_none().text_color(t.working).spin(900);
    if (status === "blocked") return div().size(14).flex_none().rounded(4).bg(t.blocked + "26").text_size(10.5).font_bold().text_color(t.blocked).flex().items_center().justify_center().child("!");
    if (status === "idle") return div().size(7).mx(3).flex_none().rounded(4).border(1.5).border_color(t.idle ?? t.dim);
    return div().size(7).mx(3).flex_none().rounded(4).bg(status === "done" ? (t.done ?? t.dim) : t.dim + "00");
  }

  // What a folded machine or folder shows for what is inside it: only while
  // something is going on or needs you.
  marker(status, t) {
    if (status === "working") return svg("mods/workspace-chrome/spinner.svg").size(12).flex_none().text_color(t.working).spin(900);
    if (status === "blocked" || status === "done") return div().size(7).flex_none().rounded(4).bg(t[status]);
    return null;
  }

  // The most urgent state among `rows` (spaces) and their agents.
  rollup(rows) {
    const ids = new Set(rows.map((r) => r.w.id));
    return top([...rows.map((r) => r.w.status), ...this.tops.filter((a) => ids.has(a.space)).map((a) => this.urgency.get(a.address))]);
  }

  // A row's tooltip: the name in full, model and effort, context and prompt
  // cache from the labels the agents' statusLines set, and the running
  // version when it's outdated. `claude`: a Claude Code agent, whose made-up
  // title (never its name, lib/name.js) follows the name.
  details(name, labels, now, outdated, latest, claude) {
    const parts = [];
    const model = labels?.["agent.model"];
    if (model) parts.push([model, labels["agent.effort"]].filter(Boolean).join(" "));
    const pct = parseInt(labels?.["agent.ctx"], 10);
    const k = labels?.["agent.ctxk"];
    if (!Number.isNaN(pct)) parts.push(`context ${pct}%${k ? ` (${k}k)` : ""}`);
    const until = parseInt(labels?.["agent.cache_until"], 10);
    if (!Number.isNaN(until)) {
      const left = Math.floor((until * 1000 - now) / 60000);
      parts.push(left < 0 ? "cache cold" : `cache ${left < 1 ? "<1" : left}m left`);
    }
    if (labels?.[KEEP]) parts.push("kept warm");
    if (outdated) parts.push(`${labels["agent.version"]}, ${latest} installed`);
    const inside = parseSubagents(labels).length;
    const title = claude && labels?.[AUTO_TITLE];
    return [name, title ? `Claude Code's title: ${title}` : "", parts.join(" · "), inside ? `${inside} sub-agent${inside === 1 ? "" : "s"} inside` : "", "Right-click for options"].filter(Boolean).join("\n");
  }

  // An agent under its space, and its sub-agents: app, name, kept-warm flame,
  // its tab (`tabbed`: its space has several), age (or the cache time left
  // when that's running out) and state. Blocked or done, it is boxed in that
  // state's color, a blocked one with what it asks on a second line. `lead`:
  // how far in its icon starts.
  // `w`: its space. Its pane's branch label shows when that works in another
  // checkout than the space.
  agentRows(t, a, lead, tabbed, now, cx, w) {
    const key = `ag-${a.address}`;
    const term = this.terms.get(a.address);
    const labels = term?.labels;
    const name = agentName(a, term);
    const urgency = this.urgency.get(a.address);
    const subs = this.subs(this.all, a.address);
    const inside = parseSubagents(labels).length;
    const pic = icon(a.program, 14, t.foreground);
    const when = this.changed[a.address]?.at;
    const expiring = cacheExpiring(urgency, labels, now);
    const left = Math.floor((parseInt(labels?.["agent.cache_until"], 10) * 1000 - now) / 60000);
    const { latest, outdated, session } = agentVersion(a.app, a.address, labels, cx);
    const restart = outdated && session ? { app: a.app, latest, session } : null;
    const boxed = urgency === "blocked" || urgency === "done";
    const color = urgency === "blocked" ? t.blocked : (t.done ?? t.dim);
    // A sub-agent waiting on you asks through its parent's box.
    const kid = urgency === "blocked" && a.status !== "blocked"
      ? subs.map((s) => s.t).find((k) => kidStatus(k, this.listed) === "blocked")
      : null;
    const ask = (kid?.labels ?? labels)?.["agent.ask"];
    const away = w ? this.paneBadge(w, a) : null;
    const line = h_flex().gap(8).items_center()
      .when(Boolean(pic), (el) => el.child(div().id(`fold-${key}`)
        .when(subs.length > 0, (el) => el.on_click((_e, cx) => { cx.stop_propagation(); this.toggle(key, cx); }))
        .child(pic)))
      .child(div().flex_1().min_w(0).truncate().when(boxed, (el) => el.font_medium())
        .text_color(urgency === "idle" && !a.focused ? t.muted : t.foreground).child(name))
      .when(subs.length > 0 && this.closed.has(key), (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(String(subs.length))))
      .when(outdated, (el) => el.child(div().size(5).flex_none().rounded(3).bg(ORANGE)))
      .when(inside > 0, (el) => el.child(h_flex().id(`inner-${a.address}`).flex_none().h(16).px(5).gap(3).items_center().rounded(4)
        .bg(t.hover).text_size(10.5).text_color(t.muted)
        .child(svg("mods/space-tree/subagents.svg").size(10).flex_none())
        .child(String(inside))))
      .when(Boolean(labels?.[KEEP]), (el) => el.child(svg("mods/pane-header/flame.svg").size(10).flex_none().text_color(t.ansi2)))
      // An icon, not "T1", which reads like the terminal address t1.
      .when(tabbed && Boolean(a.tab_name), (el) => el.child(h_flex().id(`tab-${a.address}`).flex_none().max_w(52).gap(3).items_center()
        .text_size(11).text_color(t.dim)
        .child(svg("mods/space-tree/tab.svg").size(12).flex_none())
        .child(div().min_w(0).truncate().child(a.tab_name))))
      .child(expiring
        ? h_flex().flex_none().gap(3).items_center().text_size(11).text_color(ORANGE)
          .child(svg("mods/workspace-chrome/clock.svg").size(10).flex_none())
          .child(div().child(left < 1 ? "<1m" : `${left}m`))
        : div().flex_none().w(26).text_right().text_size(11).text_color(t.dim).child(when ? duration(now - when) : ""))
      .child(h_flex().w(14).flex_none().items_center().justify_center().child(this.status(t, urgency)));
    const tip = this.details(name, labels, now, outdated, latest, isClaude(a)).split("\n");
    // Its question has the second line, so the branch goes under the name here.
    if (away && urgency === "blocked") tip.splice(1, 0, `${away.kind === "repo" ? `${away.repo} · ` : ""}${away.branch ?? `@ ${away.sha ?? "detached"}`}`);
    const row = v_flex().id(key).flex_none().justify_center().gap(2).rounded(8).text_size(12.5).cursor_pointer()
      .on_click(() => run("pane.focus", { pane: a.pane }))
      .on_mouse_down("right", (_e, cx) => {
        cx.stop_propagation();
        this.menuOf = a.address;
        cx.notify();
        this.agentMenu(a, restart);
      })
      // No tooltip from its right-click until the pointer leaves the row: one
      // that comes up while the pointer lingers would cover the menu's top.
      .on_hover((over, cx) => {
        if (over || this.menuOf !== a.address) return;
        this.menuOf = null;
        cx.notify();
      })
      .when(this.menuOf !== a.address, (el) => el.tooltip(tip.join("\n")))
      .child(line)
      // What it asks takes the second line over the branch.
      .when(Boolean(away) && urgency !== "blocked", (el) => el.child(this.branchLine(t, `bl-${a.address}`, away)));
    const drawn = boxed
      // The border takes 1 px of each side's padding.
      ? row.pl(lead - 1).pr(7).py(5).bg(color + "14").border_1().border_color(color + "40").hover((s) => s.bg(color + "24"))
        .when(urgency === "blocked", (el) => el.child(div().pl(22).truncate().text_size(11).text_color(t.blocked)
          .child(ask ? (kid ? `${kid.labels?.[NAME] || kid.name || "Sub-agent"}: ${ask}` : ask) : "Needs you")))
      : row.h(away ? 40 : 26).pl(lead).pr(8).when(a.focused, (el) => el.bg(t.hover)).hover((s) => s.bg(t.hover));
    return [drawn, ...(this.closed.has(key) ? [] : subs.map((s) => this.subRow(t, s, lead)))];
  }

  // An agent row's second line, where its pane works (`b`, a badge() of kind
  // worktree or repo), under the name: the compare icon and the branch for a
  // worktree of the space's repo, the repo's name and the branch for another
  // repo, `@ sha` when detached. A click copies the branch (the commit,
  // detached) and goes no further.
  branchLine(t, id, b) {
    const mono = settings().font_family ?? "JetBrains Mono";
    const text = b.branch ?? b.sha ?? "";
    return h_flex().id(id).pl(22).h(14).gap(5).items_center().overflow_hidden().text_size(10.5)
      .on_click((_e, cx) => {
        cx.stop_propagation();
        if (text) copy(text);
      })
      .when(b.kind === "repo", (el) => el
        .child(div().flex_none().max_w(96).truncate().text_size(11).text_color(t.foreground).child(b.repo))
        .child(div().flex_none().text_color(t.dim).child("·")))
      .when(b.kind === "worktree" && Boolean(b.branch), (el) => el.child(svg("mods/workspace-chrome/git-compare.svg").size(10).flex_none().text_color(t.ansi5)))
      .child(div().min_w(0).truncate().font_family(mono).text_color(b.branch ? t.accent : t.dim).child(b.branch ?? `@ ${b.sha ?? "detached"}`));
  }

  // Agent `a`'s pane's badge() in space `w`, when it works elsewhere than `w`.
  paneBadge(w, a) {
    const p = this.ps.find((p) => p.pane === a.pane);
    const k = p ? this.paneKey(w, p) : null;
    const b = k ? badge(this.git[k], this.git[this.where(w, this.ps)]) : null;
    return b?.kind === "worktree" || b?.kind === "repo" ? b : null;
  }

  // The other checkouts space `w`'s panes work in (lib/place.js elsewhere());
  // none until the space's own git is known.
  others(w) {
    const a = this.git[this.where(w, this.ps)];
    if (a === undefined) return [];
    const tabs = new Set((w.tabs ?? []).map((c) => c.id));
    return elsewhere(a, this.ps.filter((p) => tabs.has(p.tab)).map((p) => this.git[this.paneKey(w, p)] ?? null));
  }

  // "+N" for the other checkouts `w`'s panes work in, one per line in its
  // tooltip; null when there are none.
  alsoChip(w, t) {
    const o = this.others(w);
    if (!o.length) return null;
    const tip = o.map((b) => `${b.kind === "repo" ? b.repo : "worktree"} · ${b.branch ?? `@ ${b.sha ?? "detached"}`}`).join("\n");
    return div().id(`also-${w.id}`).flex_none().px(6).rounded(5).bg(t.hover).text_size(10.5).text_color(t.muted).tooltip(tip).child(`+${o.length}`);
  }

  // A pin when one of `rows`' spaces has a pinned home; null otherwise.
  pinMark(rows, t) {
    const homes = shared(HOMES) ?? {};
    const pin = rows.map((r) => homes[r.w.id]).find(Boolean);
    return pin ? div().id(`pin-${rows[0].w.id}`).flex_none().p(1).tooltip(`Home pinned: ${pin}`)
      .child(svg("mods/workspace-chrome/pin.svg").size(12).text_color(t.accent)) : null;
  }

  subRow(t, s, lead) {
    const k = s.t;
    const pic = icon(k.program, 14, t.foreground);
    const on = k.address === focused()?.agent;
    return h_flex()
      .id(`sub-${k.address}`)
      .pl(lead + 22)
      .pr(8)
      .rounded(8)
      .h(26)
      .flex_none()
      .items_center()
      .text_size(12.5)
      .when(on, (el) => el.bg(t.hover))
      .hover((el) => el.bg(t.hover))
      .on_click(() => peekAgent(k.address))
      .on_mouse_down("right", (_e, cx) => { cx.stop_propagation(); this.subMenu(k); })
      .children(s.lines.map((l) => div().self_start().mt(-4).w(9).h(17).mr(4).flex_none()
        .when(Boolean(l), (el) => el.border_l(1.5).border_color(t.input))
        .when(l === "└" || l === "├", (el) => el.border_b(1.5).rounded_bl(6))))
      .when(Boolean(pic), (el) => el.child(div().mr(8).child(pic)))
      .child(div().flex_1().truncate().text_color(on ? t.foreground : t.muted).child(k.labels?.[NAME] || k.name || k.template || k.program?.name || k.address))
      .when(Boolean(k.labels?.[KEEP]), (el) => el.child(svg("mods/pane-header/flame.svg").size(10).flex_none().mr(6).text_color(t.ansi2)))
      .child(h_flex().w(14).flex_none().items_center().justify_center().child(this.status(t, kidStatus(k, this.listed))));
  }

  // --- Rows ---

  // The shown spaces in order, each with its git.
  spaceRows() {
    const sp = spaces(), ps = this.ps;
    const ready = (w) => this.shown.has(w.id) || this.where(w, ps) in this.git || Date.now() - (this.born[w.id] ??= Date.now()) > 1500;
    for (const w of sp) if (!this.shown.has(w.id) && ready(w)) this.shown.add(w.id);
    return sp.map((w, i) => ({ w, i, g: this.git[this.where(w, ps)] ?? null })).filter((r) => this.shown.has(r.w.id));
  }

  // Makes `el` a row that can be dragged onto the rows that accept it
  // (lib/tree.js): `d` describes it, `n` is its place among the rows drawn,
  // `click` what a press without a move does.
  draggable(el, d, n, click, t) {
    const me = d.id ?? d.key;
    return el.relative()
      .when(this.pressed?.me === me && this.over !== me, (el) => el.opacity(0.5))
      .when(Boolean(this.pressed) && this.over === me && this.pressed.me !== me, (el) => el.child(
        div().absolute().left(0).right(0).h(2).bg(t.accent)
          .when(this.pressed.n < n, (line) => line.bottom(0))
          .when(this.pressed.n > n, (line) => line.top(0)),
      ))
      .on_mouse_down("left", () => {
        this.pressed = { ...d, me, n };
        this.over = me;
      })
      .on_mouse_move((_e, cx) => {
        if (!this.pressed) return;
        const over = this.pressed.me === me || accepts(this.pressed, d) ? me : null;
        if (this.over !== over) {
          this.over = over;
          cx.notify();
        }
      })
      .on_mouse_up("left", (_e, cx) => {
        const from = this.pressed, over = this.over;
        this.pressed = null;
        this.over = null;
        if (from && over === me && from.me !== me) this.drop(from, d);
        else if (from?.me === me) click(cx);
        cx.notify();
      });
  }

  drop(from, to) {
    const sp = spaces();
    const on = (s) => (s.machine ?? null) === from.machine;
    const mine = this.folders.filter((f) => f.machine === from.machine);
    for (const move of drop(mine, from, to, sp.filter(on).map((s) => s.id), sp.findIndex(on))) run("space.move", move);
  }

  // `w`'s color with `letter` on it; `away`: its machine isn't connected.
  avatar(w, letter, t, away) {
    const color = (shared("space.colors") ?? {})[w.id] ?? "ansi6";
    const fill = color.startsWith("#") ? color : (MARK[color] ?? t[color]);
    return h_flex().size(16).flex_none().rounded(4).bg(fill).items_center().justify_center().text_size(9.5).font_bold().text_color("#ffffff")
      .when(away, (el) => el.opacity(0.45)).child([...letter][0]?.toUpperCase() ?? "?");
  }

  branch(g, t, quiet) {
    return g.branch
      ? div().min_w(0).truncate().font_family(settings().font_family ?? "JetBrains Mono").text_size(11).text_color(quiet ? t.dim : t.accent).child(g.branch)
      : div().min_w(0).truncate().text_size(11).text_color(t.dim).child("detached");
  }

  chevron(open, t) {
    return svg(`mods/workspace-chrome/chevron-${open ? "down" : "right"}.svg`).size(11).flex_none().text_color(t.dim);
  }

  hover(el, key) {
    return el.on_hover((over, cx) => {
      if (over) this.hovered = key;
      else if (this.hovered === key) this.hovered = null;
      cx.notify();
    });
  }

  // A repo with several spaces open: the avatar of its first, its name, how
  // many, and folded, a pinned home inside and the most urgent state inside.
  // Open, the checkout rows show those. `away`: its machine isn't connected.
  folderRow(f, n, t, away) {
    const open = !this.closed.has(f.key);
    const mark = open || away ? null : this.marker(this.rollup(f.rows), t);
    const pin = open ? null : this.pinMark(f.rows, t);
    const row = h_flex().id(`folder-${f.rows[0].w.id}`).h(28).flex_none().px(6).gap(8).items_center().rounded(6).hover((s) => s.bg(t.hover))
      .on_mouse_down("right", () => this.folderMenu(f))
      .child(this.avatar(f.rows[0].w, f.repo, t, away))
      .child(div().flex_1().min_w(0).truncate().font_medium().text_color(away ? t.dim : t.foreground).child(f.repo))
      .when(Boolean(pin), (el) => el.child(pin))
      .when(Boolean(mark), (el) => el.child(mark))
      .child(div().flex_none().text_size(11).text_color(t.dim).child(String(f.rows.length)))
      .when(!open || this.hovered === f.key, (el) => el.child(this.chevron(open, t)));
    return this.draggable(this.hover(row, f.key), { kind: "folder", machine: f.machine, key: f.key }, n, (cx) => this.toggle(f.key, cx), t);
  }

  // A folder that is one space: the space's avatar and name, then its branch
  // when that isn't master/main, else the repo's name when it differs, else
  // the folder's last part outside git. `kids`: it has agents to fold.
  singleRow(f, n, t, away, kids) {
    const { w, g } = f.rows[0];
    const open = !this.closed.has(f.key);
    const mark = open || away ? null : this.marker(this.rollup(f.rows), t);
    const folder = g ? null : this.placeOf(w, this.ps);
    const dim = (text) => div().min_w(0).truncate().text_size(11).text_color(t.dim).child(text);
    const pin = this.pinMark(f.rows, t), also = this.alsoChip(w, t);
    const row = h_flex().id(`space-${w.id}`).h(28).flex_none().px(6).gap(8).items_center().rounded(6)
      .when(w.active, (el) => el.bg(t.selected))
      .when(!w.active, (el) => el.hover((s) => s.bg(t.hover)))
      .on_mouse_down("right", () => this.spaceMenu(w))
      .child(this.avatar(w, w.name, t, away))
      .child(div().flex_none().max_w(150).truncate().font_medium().text_color(away ? t.dim : t.foreground).child(w.name))
      .when(Boolean(pin), (el) => el.child(pin))
      .child(h_flex().flex_1().min_w(0).gap(6).justify_end().items_center()
        .when(Boolean(g?.linked), (el) => el.child(svg("mods/workspace-chrome/git-compare.svg").size(10).flex_none().text_color(t.ansi5)))
        .when(Boolean(g) && !plain(g?.branch), (el) => el.child(this.branch(g, t, away)))
        .when(Boolean(g) && plain(g?.branch) && g.name.toLowerCase() !== w.name.toLowerCase(), (el) => el.child(dim(g?.name)))
        .when(Boolean(folder), (el) => el.child(dim(`${base(folder ?? "")}/`)))
        .when(Boolean(also), (el) => el.child(also)))
      .when(Boolean(mark), (el) => el.child(mark))
      .when(kids && (!open || this.hovered === f.key), (el) => el.child(div().id(`fold-${w.id}`).flex_none()
        .on_mouse_down("left", (_e, cx) => { cx.stop_propagation(); this.toggle(f.key, cx); })
        .child(this.chevron(open, t))));
    return this.draggable(this.hover(row, f.key), { kind: "folder", machine: f.machine, key: f.key }, n, () => run("space.select", { id: w.id }), t);
  }

  // A space in a folder of several: its icon (branch for the main checkout,
  // compare for a linked worktree), a name somebody gave it, and its branch.
  checkoutRow(f, r, n, t, away) {
    const { w, g } = r;
    const { name, quiet } = label(r);
    const also = this.alsoChip(w, t), pin = this.pinMark([r], t);
    const row = h_flex().id(`space-${w.id}`).h(26).flex_none().px(6).gap(7).items_center().rounded(6).text_size(12.5)
      .when(w.active, (el) => el.bg(t.selected))
      .when(!w.active, (el) => el.hover((s) => s.bg(t.hover)))
      .on_mouse_down("right", () => this.spaceMenu(w))
      .child(svg(`mods/workspace-chrome/${g.linked ? "git-compare" : "git-branch"}.svg`).size(12).flex_none().text_color(g.linked && !away ? t.ansi5 : t.dim))
      .when(Boolean(name), (el) => el.child(div().flex_none().max_w(110).truncate().font_medium().text_color(away ? t.dim : t.foreground).child(name)))
      .child(h_flex().flex_1().min_w(0).when(Boolean(name), (el) => el.justify_end()).child(this.branch(g, t, quiet || away)))
      .when(Boolean(pin), (el) => el.child(pin))
      .when(Boolean(also), (el) => el.child(also));
    return this.draggable(row, { kind: "space", machine: f.machine, key: f.key, id: w.id, fixed: !g.linked }, n, () => run("space.select", { id: w.id }), t);
  }

  foldMachine(m, cx) {
    this.folded.has(m) ? this.folded.delete(m) : this.folded.add(m);
    localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
    cx.notify();
  }

  // A machine: its device in a tile, name over OS and connection. Its + and
  // chevron show on hover (the chevron always, once folded); folded, the most
  // urgent state inside shows before the count. `rows`: its spaces.
  machineHead(m, machine, connected, folded, rows, t) {
    const host = hostOf(m ?? this.local);
    const state = (machine?.state ?? "asleep").replace(/_/g, " ");
    const key = m ?? "local";
    const shown = this.hovered === `machine-${key}`;
    const sub = [m && !connected ? state : null, host.os, m ? null : "this computer"].filter(Boolean).join(" · ");
    const mark = folded && connected ? this.marker(this.rollup(rows), t) : null;
    const head = h_flex().id(`machine-${key}`).h(34).flex_none().mt(10).gap(9).pl(2).pr(6).items_center().cursor_pointer().rounded(8)
      .on_click((_e, cx) => this.foldMachine(m, cx))
      .child(div().size(26).flex_none().rounded(7).bg(t.selected).flex().items_center().justify_center()
        .child(svg(`mods/space-tree/${host.device}.svg`).size(15).text_color(connected ? t.foreground : t.dim)))
      .child(v_flex().flex_1().min_w(0)
        .child(div().truncate().font_semibold().text_color(connected ? t.foreground : t.muted).child(host.label ?? "This computer"))
        .child(h_flex().gap(5).items_center().text_size(10.5).text_color(t.dim)
          .when(Boolean(m), (el) => el.child(div().size(6).flex_none().rounded(3).bg(connected ? t.ansi2 : t.dim)))
          .child(div().min_w(0).truncate().child(sub))))
      .when(Boolean(mark), (el) => el.child(mark))
      .child(div().flex_none().text_size(11).text_color(t.dim).child(String(rows.length)))
      .when(connected && shown, (el) => el.child(div().id(`machine-add-${key}`).size(20).flex_none().rounded(5).flex().items_center().justify_center()
        .text_color(t.dim).hover((s) => s.bg(t.hover).text_color(t.foreground))
        .on_click((_e, cx) => { cx.stop_propagation(); run("space.new", { machine: m ?? "" }); })
        .child(svg("mods/workspace-chrome/plus.svg").size(12))))
      .when(shown || folded, (el) => el.child(this.chevron(!folded, t)));
    return this.hover(head, `machine-${key}`);
  }

  // The rail's row for a space: its number (its Alt key), and a dot in its
  // state's color while it is working, needs you or is done.
  compact({ w, i }, t) {
    const loud = w.status === "working" || w.status === "blocked" || w.status === "done";
    return h_flex()
      .id(`space-${w.id}`)
      .h(26)
      .flex_none()
      .justify_center()
      .gap(4)
      .when(w.active, (el) => el.bg(t.raised))
      .hover((s) => s.bg(t.hover))
      .on_click(() => run("space.select", { id: w.id }))
      .child(div().text_color(w.active ? t.foreground : t.muted).child(String(i + 1)))
      .when(loud, (el) => el.child(div().text_size(9).text_color(t[w.status]).child("●")));
  }

  // Every row, flat: one scroll area whose direct children can be scrolled to.
  // Also sets `folders` (for drops) and `order`: the agents top to bottom,
  // each with the machine and folder it is under and the row it is at (its
  // parent's while that is folded).
  rows(t, collapsed, now, cx) {
    const listed = this.spaceRows();
    this.folders = folders(listed);
    this.order = [];
    const remote = [...new Set([...listed.map((r) => r.w.machine).filter(Boolean), ...this.machines.map((m) => m.name)])].sort();
    const loading = (m) => {
      const layout = machines().find((k) => k.name === m)?.layout;
      return layout === "loading" || (!layout && this.machines.some((k) => k.name === m && k.state === "connected"))
        || spaces().some((s) => (s.machine ?? null) === m && !this.shown.has(s.id));
    };
    const loadingRow = (m) => div().id(`machine-loading-${m ?? "local"}`).h(28).flex_none().px(8).text_size(12).text_color(t.dim).child(collapsed ? "…" : "Loading…");
    const emptyRow = (m) => h_flex().id(`machine-new-${m ?? "local"}`).h(28).flex_none().px(8).gap(7).items_center().rounded(7)
      .text_size(12).text_color(t.dim).hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click(() => run("space.new", { machine: m ?? "" }))
      .child(svg("mods/workspace-chrome/plus.svg").size(12)).when(!collapsed, (el) => el.child("New space there"));
    const out = [];
    // Its agents, noted in `order` and, when `draw`, drawn through `wrap`.
    const agentsOf = (f, r, lead, wrap, draw) => {
      for (const a of this.tops.filter((a) => a.space === r.w.id)) {
        this.order.push({ a, machine: f.machine, folder: f.key, at: draw ? out.length : out.length - 1 });
        if (draw) out.push(...this.agentRows(t, a, lead, (r.w.tabs?.length ?? 0) > 1, now, cx, r.w).map(wrap));
      }
    };
    // The rail keeps the shipped flat list.
    if (collapsed && !remote.length) {
      for (const f of this.folders) for (const r of f.rows) agentsOf(f, r, 0, null, false);
      return loading(null) && !listed.length ? [loadingRow(null)] : listed.map((r) => this.compact(r, t));
    }
    // The lines the rows hang off: a machine's, and inside it a folder's.
    const inMachine = (el) => div().flex_none().ml(14).pl(8).pb(1).border_l(1.5).border_color(t.border).child(el);
    const inFolder = (el) => div().flex_none().ml(14).pl(8).border_l(1.5).border_color(t.border)
      .child(div().ml(13).pl(5).pb(1).border_l(1).border_color(t.border).child(el));
    let n = 0;
    for (const m of [null, ...remote]) {
      const mine = listed.filter((r) => (r.w.machine ?? null) === m);
      const machine = this.machines.find((k) => k.name === m);
      const connected = !m || machine?.state === "connected";
      const folded = this.folded.has(m);
      if (collapsed) {
        out.push(h_flex().id(`machine-${m ?? "local"}`).h(26).flex_none().items_center().justify_center().text_color(t.dim)
          .cursor_pointer().hover((s) => s.bg(t.hover))
          .on_click((_e, cx) => this.foldMachine(m, cx))
          .child(svg(`mods/space-tree/${hostOf(m ?? this.local).device}.svg`).size(13).flex_none()));
        if (!folded) out.push(...(mine.length ? mine.map((r) => this.compact(r, t)) : [loading(m) ? loadingRow(m) : emptyRow(m)]));
      } else {
        out.push(this.machineHead(m, machine, connected, folded, mine, t));
        if (!folded && !mine.length) out.push(inMachine(loading(m) ? loadingRow(m) : emptyRow(m)));
      }
      for (const f of this.folders.filter((f) => f.machine === m)) {
        // A machine that is away keeps its rows, dimmed, without their agents.
        const draw = !collapsed && !folded && connected && !this.closed.has(f.key);
        const rows = !collapsed && !folded;
        if (f.single) {
          const kids = connected && this.tops.some((a) => a.space === f.rows[0].w.id);
          if (rows) out.push(inMachine(this.singleRow(f, n++, t, !connected, kids)));
          // Its agents' icons sit under its name.
          agentsOf(f, f.rows[0], 30, inMachine, draw);
          continue;
        }
        if (rows) out.push(inMachine(this.folderRow(f, n++, t, !connected)));
        for (const r of f.rows) {
          if (rows && !this.closed.has(f.key)) out.push(inFolder(this.checkoutRow(f, r, n++, t, !connected)));
          agentsOf(f, r, 25, inFolder, draw);
        }
      }
    }
    return out;
  }

  render(cx) {
    const t = theme();
    if (props()?.end) return this.endDialog(t);
    if (props()?.rename) return this.renameDialog(t);
    if (props()?.menu || props()?.folder) return this.menuPopup(t);
    this.ps = panes();
    const collapsed = narrow();
    const now = Date.now();
    const palette = ["ansi6", "ansi3", "ansi4", "ansi5", "ansi2", "ansi1"];
    const sp = spaces();
    const ids = new Set(sp.map(p => p.id));
    const kept = Object.fromEntries(Object.entries(shared("space.colors") ?? {}).filter(([id]) => ids.has(id)));
    let changed = Object.keys(kept).length !== Object.keys(shared("space.colors") ?? {}).length;
    for (const p of sp) {
      if (kept[p.id] || p.name === "~") continue;
      const uses = c => Object.values(kept).filter(v => v === c).length;
      kept[p.id] = palette.reduce((best, c) => uses(c) < uses(best) ? c : best);
      changed = true;
    }
    if (changed) setShared("space.colors", kept);
    const homes = shared(HOMES) ?? {};
    const pinned = Object.fromEntries(Object.entries(homes).filter(([id]) => ids.has(id)));
    if (Object.keys(pinned).length !== Object.keys(homes).length) setShared(HOMES, pinned);
    this.readAgents(now);
    const rows = this.rows(t, collapsed, now, cx);
    setAgentOrder(this.order.map((o) => o.a.address));
    // goTo opened the agent's machine and folder, so its own row is drawn now.
    if (this.reveal) {
      const at = this.order.find((o) => o.a.address === this.reveal)?.at;
      if (at !== undefined) this.scroll.scroll_to_item(at);
      this.reveal = null;
    }
    const count = (status) => this.tops.filter((a) => this.urgency.get(a.address) === status).length;
    const chip = (status, n, text) => div().id(`chip-${status}`).flex_none().px(6).h(18).rounded(5).flex().items_center()
      .bg(t[status] + "26").text_size(10.5).font_semibold().text_color(t[status]).cursor_pointer()
      .hover((s) => s.bg(t[status] + "40"))
      .on_click((_e, cx) => this.goTo(status, cx)).child(`${n} ${text}`);
    const blocked = count("blocked"), done = count("done");
    return v_flex().size_full().min_h(0).bg(t.chrome).text_size(13)
      .child(h_flex().h(31).flex_none().pl(16).pr(10).gap(8).items_center().text_size(11.5).text_color(t.dim)
        .when(collapsed, (el) => el.justify_center().px(0))
        .when(!collapsed, (el) => el.child(div().flex_1().child("Spaces"))
          .when(blocked > 0, (el) => el.child(chip("blocked", blocked, blocked === 1 ? "needs you" : "need you")))
          .when(done > 0, (el) => el.child(chip("done", done, "done"))))
        .child(div().id("space-new").size(26).flex_none().flex().items_center().justify_center().rounded(6).hover(s => s.bg(t.hover).text_color(t.foreground))
          .on_click(() => run("space.new")).child(svg("mods/workspace-chrome/plus.svg").size(14))))
      .child(v_flex().id("tree").flex_1().min_h(0).px(collapsed ? 0 : 8).pb(14).overflow_y_scrollbar().mode("always").track_scroll(this.scroll)
        .on_mouse_up("left", (_e, cx) => { this.pressed = null; this.over = null; cx.notify(); })
        .children(rows))
      .when(collapsed, (el) => el.child(h_flex().h(28).flex_none().items_center().justify_center()
        .child(div().id("collapse").text_size(13).text_color(t.dim).hover((s) => s.text_color(t.foreground))
          .on_click(toggleSidebar).child("»"))));
  }
}
