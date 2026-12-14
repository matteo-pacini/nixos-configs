// The sidebar: machines, the spaces on each and the terminals in each space,
// as one tree.
// - A machine is a header with a drawing of the machine itself, its OS, how
//   many spaces it has and its connection.
// - A space is a named category of terminals, tied to no folder: its row has
//   its color, name and terminal count.
// - A terminal is a row under its space, in tab and pane order: an agent, a
//   shell or a full-screen program. It says what it is and its state, then
//   where it works: the folder, and in a repo the checkout, branch and the
//   branch's pull request. One that needs you shows what it asks, boxed in
//   that state's color; one that has finished is boxed too. A terminal's hc
//   children (sub-agents, commands it ran with `hc run`) hang under it,
//   folded until its chevron opens them, and a click opens one in its own
//   peek dialog (the agent-peek mod).
// Click a space to show it, a terminal to focus it, a machine's, a space's or
// a terminal's chevron to fold it; right-click for a menu; drag a space within
// its machine. The header counts the agents that need you or are done; a click
// goes to the next one. The header's and a machine's + open the New space
// dialog.
// The same mod draws its own overlays, by props: the agent menu ({ menu }),
// a sub-agent's menu ({ menu, sub }), the Rename agent dialog ({ rename }),
// the New space dialog ({ newspace }) and the dialog that quits or closes an
// agent ({ end }, also opened by pane-menu).
// Derived from herdr-app's shipped `spaces` and `agents` mods.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex, InputState, Input, ScrollHandle } from "gpui-base";
import { spaces, machines, panes, agents, terminals, focused, run, openOverlay, closeOverlay, hc, exec, theme, shared, setShared, setAgentOrder, settings, watchFolder, window, layout, notify, props, pickFolder } from "herdr";
import { icon, find, narrow, stateMark, MARK, spaceColor } from "./lib/ui.js";
import { JOB, sendPlan, sendItem, send } from "./lib/send.js";
import { worktreeItem } from "./lib/worktrees.js";
import { copy } from "./lib/context.js";
import { paneCwd, placeKey, badge, folderName, shortFolder } from "./lib/place.js";
import { HOSTS, SELF } from "./lib/hosts.js";
import { gitInfo, origin, plain } from "./lib/git.js";
import { lookup, nextDelay, onGitHub } from "./lib/pr.js";
import { APPS, agentVersion, restartAgent, endAgent } from "./lib/agents.js";
import { endPlan, endHeight, parseSubagents, quitHint, kidStatus } from "./lib/end.js";
import { KEEP, newWarmFailures } from "./lib/warm.js";
import { NAME, AUTO_TITLE, agentName, paneName, isClaude, renameValue, renameLabels, openRename } from "./lib/name.js";
import { top, drop, accepts, next } from "./lib/tree.js";
import * as metrics from "./lib/metrics.js";

// A machine missing from HOSTS (lib/hosts.js, the SSH mesh by the lower-case
// name hc uses) is drawn as a server with no OS.
const hostOf = (name) => HOSTS[name?.toLowerCase()] ?? { label: name, device: "server", drawing: null, os: null };
// Machines that share a drawing (one laptop booting two systems) say their OS
// under it on the rail.
const SHARED = new Set(Object.values(HOSTS).map((h) => h.drawing).filter((d, i, all) => d && all.indexOf(d) !== i));

// Changes made outside Herdr (an editor's save, a commit in another app): looked
// for this often, in repos the list shows, while the window is in front.
const FALLBACK = 60000;
// About how many characters of a folder fit on a row's second line.
const FOLDER_CHARS = 34;
// How long a fold eases, in ms.
const SLIDE = 180;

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

const machineOf = (address) => (address?.includes("/") ? address.split("/")[0] : null);

function toggleSidebar() {
  const width = find(layout(), "sidebar")?.size?.px;
  if (!narrow()) setShared("sidebar.width", width);
  // Other mods may still read the flag rather than the width.
  setShared("sidebar.collapsed", !narrow());
  run("layout.resize", { id: "sidebar", px: narrow() ? (shared("sidebar.width") ?? 340) : window()?.platform === "macos" ? 76 : 44 });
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
    sendItem(p.menu),
    ...(APPS[p.app] && p.git !== "none" ? [worktreeItem(p)] : []),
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

const menuItems = (p) => (p.sub ? endItems(p, false) : agentItems(p));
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

// Turns a folder typed in the New space dialog (`~` allowed) into the whole
// path on its machine, run there as `sh -c RESOLVE sh <folder>`; fails when
// there is no such folder.
const RESOLVE = 'p=$1; case $p in "~") p=$HOME;; "~/"*) p="$HOME/${p#"~/"}";; esac; cd -- "$p" 2>/dev/null && pwd';

// Opens the New space dialog for `machine` (null: this computer), its folder
// field starting at `start`.
function openNewSpace(machine, start) {
  openOverlay({ mod: "space-tree", kind: "dialog", width: 420, height: 304, props: { newspace: { machine, start } } });
}

// `cwd` with the home folder as `~`, for the dialog's field.
const tilde = (cwd) => (cwd ? cwd.replace(/^(\/home\/[^/]+|\/Users\/[^/]+|\/root)(?=\/|$)/, "~") : "~");

export default class Tree extends View {
  init(_props, cx) {
    if (props()?.end) return this.initEnd(cx);
    if (props()?.rename) return this.initRename();
    if (props()?.newspace) return this.initNewSpace();
    if (props()?.menu) return this.initMenu(cx);
    this.git = {}; // placeKey() -> lib/git.js info, null: not a repo
    this.checked = {}; // placeKey() -> when it was last looked at
    this.unsure = new Set(); // placeKey()s git couldn't answer for (a machine away)
    this.pending = new Set(); // placeKey()s to look at next
    this.busy = {}; // pane -> an agent working or a program in front of its shell
    this.ready = {}; // machine -> its layout was readable at the last look
    this.watching = new Set(); // local repos' git folders
    this.prs = {}; // JSON [repo, branch] -> { pr (null: none), next: when to ask again }
    this.prAt = {}; // JSON [repo, branch] -> a place with that branch checked out, { on, cwd }
    this.prWanted = new Set(); // JSON [repo, branch]s to ask gh about next
    this.origins = {}; // repo -> its origin's URL, null without one
    this.ran = {}; // pane -> { what: what is in front of its shell, at: since when }
    this.pressed = null; // the row a drag started on
    this.over = null; // the row it would drop on
    this.hovered = null;
    this.menuOf = null; // the agent whose row was right-clicked, while the pointer is still on it
    this.machines = [];
    this.folded = new Set(JSON.parse(localStorage.getItem("machines.folded") ?? "[]"));
    // Folded spaces (`sp-<id>`).
    this.closed = new Set(JSON.parse(localStorage.getItem("folded") ?? "[]"));
    // Terminals' folds are kept in `agents.open` (below), where absent means
    // folded, so `ag-<address>` entries here mean nothing and are dropped.
    const stale = [...this.closed].filter((id) => id.startsWith("ag-"));
    for (const id of stale) this.closed.delete(id);
    if (stale.length) localStorage.setItem("folded", JSON.stringify([...this.closed]));
    // Terminals whose hc children are shown, by address; any other is folded.
    this.opened = new Set(JSON.parse(localStorage.getItem("agents.open") ?? "[]"));
    // Open folds this app has seen with children while their machine's
    // terminals were listed, with that machine listed ever since: the only
    // ones readAgents may forget.
    this.hadKids = new Set();
    // Each agent's last state and when it changed (ms), kept across restarts.
    this.changed = JSON.parse(localStorage.getItem("changed") ?? "{}");
    // Keep-warm failures already shown as a notification, by terminal.
    this.warned = JSON.parse(localStorage.getItem("warned") ?? "{}");
    this.scroll = ScrollHandle.new();
    this.reveal = null; // the agent to scroll to at the next render
    this.natural = {}; // slide key -> its content's height when last drawn, for a fold's ease and the pinned heading
    this.keys = []; // the drawn rows' keys, top to bottom
    this.bands = []; // the machine headings drawn: { at (row index), m, machine, connected, folded, list }
    this.motion = new Map(); // a fold easing: "sp-<id>", "ag-<address>" or "machine-<name>" -> { open, step }
    this.top = 0; // the list's scroll offset at the last look
    this.metrics = {}; // machine name ("local": this computer) -> its CPU and memory, lib/metrics.js
    this.ticks = 0; // sampling ticks while on the rail, to sample half as often there
    this.drawn = 0; // when render last ran: no sampling before the first
    this.refreshMachines(cx);
    cx.timer.every(15000, cx => this.refreshMachines(cx));
    // Names this computer's card: hc has no name for the local machine.
    this.local = SELF;
    // `git status` walks the whole tree, on another machine a process there:
    // only when its answer could have changed (see `due`).
    cx.timer.every(250, (cx) => this.checkNew(cx));
    // Ages and cache times count in minutes.
    cx.timer.every(30000, (cx) => cx.notify());
    cx.timer.every(metrics.INTERVAL, (cx) => this.sample(cx));
    cx.spawn(async () => {
      try { this.version = /^hc (\S+)/.exec((await hc(["--version"])).stdout)?.[1] ?? null; } catch {}
    });
  }

  // Starts the move pane-menu's Send to space left under JOB, one at a time.
  takeJob(cx) {
    if (!shared(JOB) || this.sending) return;
    this.sending = true;
    cx.spawn(async (cx) => {
      try {
        await this.sendJob(cx);
      } finally {
        this.sending = false;
      }
    });
  }

  // Runs that move. It waits on herdr between steps, so it runs here, in the
  // sidebar: closing the popup would end it halfway, with terminals parked.
  async sendJob(cx) {
    const job = shared(JOB);
    setShared(JOB, null);
    const name = (address) => terminals().find((k) => k.address === address)?.name || address;
    const plan = sendPlan(job.terminal, { terms: terminals(), panes: panes(), spaces: spaces() });
    const target = spaces().find((s) => s.id === job.target);
    const fail = (body) => notify({ title: `Couldn't send ${name(job.terminal)} to ${target?.name ?? "that space"}`, body, level: "error" });
    if (plan.reason) return fail(plan.reason);
    if (!target) return fail("that space is gone");
    const lost = await send(plan, target, (ms) => cx.sleep(ms));
    const back = spaces().some((s) => s.id === plan.from.id) ? plan.from.name : "the shown space";
    if (lost.length) fail(`herdr gave ${lost.map(name).join(", ")} no pane there; kept back in ${back}.`);
    cx.notify();
  }

  // --- The New space dialog ---

  initNewSpace() {
    const p = props().newspace;
    this.name = InputState.new({ value: "", placeholder: "what the space is for" });
    this.folder = InputState.new({ value: p.start ?? "~" });
    for (const input of [this.name, this.folder]) input.on("submit", (_e, cx) => this.create(cx));
    this.name.on("change", (_e, cx) => cx.notify());
    this.folder.on("change", (_e, cx) => { this.error = null; cx.notify(); });
    this.error = null;
    this.creating = false;
    this.name.focus();
  }

  // Makes the space when it has a name and its folder is there, on its
  // machine; else says what is wrong and stays open.
  create(cx) {
    const p = props().newspace;
    const name = this.name.value().trim();
    if (!name || this.creating) return;
    this.creating = true;
    cx.notify();
    cx.spawn(async (cx) => {
      let folder = null;
      try {
        const r = await exec("sh", ["-c", RESOLVE, "sh", this.folder.value().trim() || "~"], { on: p.machine });
        if (r.code === 0) folder = r.stdout.trim() || null;
      } catch {}
      this.creating = false;
      if (!folder) {
        this.error = `No such folder on ${hostOf(p.machine ?? SELF).label ?? "this computer"}`;
        return cx.notify();
      }
      run("space.new", { name, folder, machine: p.machine ?? "" });
      closeOverlay(props().overlay);
    });
  }

  newSpaceDialog(t) {
    const p = props().newspace;
    const host = hostOf(p.machine ?? SELF);
    const named = Boolean(this.name.value().trim());
    const button = (id, text, primary, off, act) => h_flex().id(id).flex_none().h(32).px(14).items_center().rounded(8)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium()
      .when(off, (el) => el.opacity(0.45))
      .when(!off, (el) => el.cursor_pointer().hover((s) => s.opacity(0.88)).on_click(act))
      .child(text);
    const field = (state, mono, edge) => Input.new(state).h(36).px(10).rounded(9).border_1().border_color(edge).bg(t.background)
      .text_size(mono ? 12 : 12.8).text_color(t.foreground)
      .when(mono, (el) => el.font_family(settings().font_family ?? "JetBrains Mono"));
    const browse = () => (_e, cx) => cx.spawn(async (cx) => {
      const chosen = await pickFolder({ prompt: "Start here" });
      if (chosen) this.folder.set_value(tilde(chosen));
      this.error = null;
      cx.notify();
    });
    return v_flex().w_full().min_h(0).p(18).bg(t.popover).text_color(t.foreground)
      .on_key_down((e, cx) => { if (e.key === "escape") { closeOverlay(props().overlay); cx.stop_propagation(); } })
      .child(div().text_size(15).font_semibold().child("New space"))
      .child(h_flex().pt(4).gap(5).items_center().text_size(11.5).text_color(t.dim)
        .child(svg(`mods/space-tree/${host.drawing ?? host.device}.svg`).size(14).flex_none())
        .child(div().child(p.machine ? host.label ?? p.machine : `${host.label ?? "This computer"} · this computer`)))
      .child(div().pt(16).pb(7).text_size(11.5).text_color(t.dim).child("Name"))
      .child(field(this.name, false, t.accent))
      .child(div().pt(16).pb(7).text_size(11.5).text_color(t.dim).child("Start in"))
      .child(h_flex().gap(8).items_center()
        .child(div().flex_1().min_w(0).child(field(this.folder, true, this.error ? t.blocked : t.input)))
        // The system's folder picker sees this computer only.
        .when(!p.machine, (el) => el.child(button("ns-browse", "Browse", false, false, browse()))))
      .child(div().pt(6).text_size(11.5).text_color(this.error ? t.blocked : t.dim)
        .child(this.error ?? "Where its first terminal opens. Later terminals go wherever they like."))
      .child(h_flex().pt(20).gap(8).items_center().justify_end()
        .when(!named, (el) => el.child(div().mr(4).text_size(11.5).text_color(t.dim).child("needs a name")))
        .child(button("ns-cancel", "Cancel", false, false, () => closeOverlay(props().overlay)))
        .child(button("ns-create", this.creating ? "Creating…" : "Create", true, !named || this.creating, (_e, cx) => this.create(cx))));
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
  // `git`: what the sidebar knows of its folder, "repo", "none" or "unknown".
  agentMenu(a, restart = null) {
    const key = this.keyOf(a.address);
    const p = { menu: a.address, value: renameValue(a, this.terms.get(a.address)), claude: isClaude(a), blocked: a.status === "blocked",
      restart, busy: a.status === "blocked" || a.status === "working", app: a.app,
      git: this.git[key] ? "repo" : key in this.git && !this.unsure.has(key) ? "none" : "unknown" };
    openOverlay({ mod: "space-tree", kind: "popup", width: 220, height: menuHeight(menuItems(p)), props: p });
  }

  // A sub-agent's menu: Quit and Close.
  subMenu(k) {
    const p = { menu: k.address, sub: true, app: k.report?.app, blocked: kidStatus(k, this.listed) === "blocked" };
    openOverlay({ mod: "space-tree", kind: "popup", width: 200, height: menuHeight(menuItems(p)), props: p });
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
        else if (e.key === "enter" || (e.key === "right" && list[this.at]?.hint === "▸")) this.chooseMenu(this.at);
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
      .child(h_flex().w(14).flex_none().items_center().justify_center().child(stateMark(t, k.status)));
    const inner = (k) => {
      // Pending and waiting (on its own background work) still run; only a
      // teammate between messages is idle.
      const status = k.status === "idle" ? "idle" : "working";
      return h_flex().h(24).gap(8).items_center().text_size(12.5)
        .child(svg("mods/space-tree/subagents.svg").size(12).flex_none().text_color(t.muted))
        .child(div().flex_1().min_w(0).truncate().text_color(status === "working" ? t.foreground : t.muted).child(k.description))
        .when(Boolean(k.type), (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(k.type)))
        .child(h_flex().w(14).flex_none().items_center().justify_center().child(stateMark(t, status)));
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
    this.takeJob(cx);
    // A scrollbar drag sends no wheel event: the pinned heading follows here too.
    const top = this.scroll.offset().y;
    if (top !== this.top) {
      this.top = top;
      cx.notify();
    }
    this.terms = new Map(terminals().map((k) => [k.address, k]));
    const ps = panes();
    const at = this.places(ps);
    const due = this.due(now, ps, at);
    if (due.size) this.refreshGit(due, cx);
    this.wantPrs(now, new Set(Object.values(at)), cx);
  }

  // Where each terminal works, as placeKey()s: each terminal pane's, by pane,
  // and each live sub-agent's, by address.
  places(ps) {
    const at = {};
    for (const p of ps) {
      const k = p.terminal ? this.paneKey(p) : null;
      if (k) at[p.pane] = k;
    }
    for (const k of this.terms?.values() ?? []) {
      const key = k.parent && k.state === "live" ? this.termKey(k) : null;
      if (key) at[k.address] = key;
    }
    return at;
  }

  // Places whose git could have changed: new ones (a new pane, a cd), where a
  // command or an agent's turn just ended (a checkout, a commit, edits), those
  // on a machine that is back, and repos in view whose fallback is due. `at`:
  // places().
  due(now, ps, at) {
    const keys = new Set(Object.values(at));
    const due = new Set([...keys].filter((k) => !(k in this.git)));
    const busy = {};
    for (const p of ps) {
      if (!p.terminal) continue;
      busy[p.pane] = p.status === "working" || !(p.program?.shell || p.program?.agent);
      if (this.busy[p.pane] && !busy[p.pane] && at[p.pane]) this.sameRepo(at[p.pane], keys).forEach((k) => due.add(k));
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

  // The key pane `p` keeps its git under; null when nothing says where it works.
  paneKey(p) {
    const cwd = paneCwd(p, this.labelsOf(p.terminal));
    return cwd ? placeKey(machineOf(p.terminal), cwd) : null;
  }

  // The same for terminal `k` (a terminals() entry), for one without a pane.
  termKey(k) {
    const cwd = paneCwd({ app: k.report?.app, cwd: k.cwd }, k.labels);
    return cwd ? placeKey(machineOf(k.address), cwd) : null;
  }

  // Where the terminal at `address` works: its pane's place, else its own.
  keyOf(address) {
    const p = this.ps?.find((x) => x.terminal === address);
    if (p) return this.paneKey(p);
    const k = this.terms?.get(address);
    return k ? this.termKey(k) : null;
  }

  refreshMachines(cx) {
    cx.spawn(async cx => {
      try { const r = await hc(["machine", "ls", "--json"]); if (r.code === 0) this.machines = (JSON.parse(r.stdout).machines ?? []).filter((m) => !m.temporary); } catch {}
      this.metrics = metrics.keep(this.metrics, this.machines);
      cx.notify();
    });
  }

  // Samples this computer and each connected machine with herdr-metrics, at
  // most one run per machine at a time. Not while the window is hidden or the
  // sidebar hasn't drawn for longer than the 30 s redraw (hidden itself);
  // render starts it again. Half as often on the rail, which shows only a
  // critical dot: still under metrics.FRESH apart, so the dot doesn't blink.
  sample(cx) {
    const now = Date.now();
    this.paused = !window()?.visible || now - this.drawn > 35000;
    if (this.paused || (narrow() && this.ticks++ % 2)) return;
    for (const m of [null, ...this.machines.filter((k) => k.state === "connected").map((k) => k.name)]) {
      if (metrics.due(this.metrics[m ?? "local"], now)) this.sampleOne(m, cx);
    }
  }

  sampleOne(m, cx) {
    const k = m ?? "local";
    this.metrics[k] = { ...(this.metrics[k] ?? metrics.fresh(this.machines.find((x) => x.name === m)?.id)), busy: true };
    cx.spawn(async (cx) => {
      let r = null, why = null;
      try { r = await exec("herdr-metrics", [], { on: m, timeout: metrics.TIMEOUT }); } catch (e) { why = String(e?.message ?? e); }
      const was = this.metrics[k];
      if (!was) return; // the machine went away meanwhile
      const now = Date.now();
      const done = r?.code === 0 ? metrics.record(was, r.stdout, now) : metrics.failed(was, why ?? (typeof r.code === "number" ? `exit ${r.code}` : "no exit status"), now);
      this.metrics[k] = { ...done, busy: false };
      if (metrics.face(done, now) !== metrics.face(was, this.drawn)) this.redraw(cx);
    });
  }

  // One redraw for the runs of a tick, which end within ms of each other.
  redraw(cx) {
    if (this.redrawing) return;
    this.redrawing = true;
    cx.timer.after(50, (cx) => { this.redrawing = false; cx.notify(); });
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

  // --- Pull requests, per branch ---

  // Asks gh about the branches in view (`keys`, placeKey()s) that aren't
  // master or main, one at a time: a new one at once, then as often as
  // lib/pr.js nextDelay says. A repo whose origin isn't on GitHub isn't asked.
  wantPrs(now, keys, cx) {
    for (const key of keys) {
      const g = this.git[key];
      if (!g?.branch || plain(g.branch)) continue;
      const pk = JSON.stringify([g.repo, g.branch]);
      const [on, cwd] = JSON.parse(key);
      this.prAt[pk] = { on, cwd };
      if (this.prs[pk] && now < this.prs[pk].next) continue;
      // Asked now: not due again until the answer sets when.
      this.prs[pk] = { pr: this.prs[pk]?.pr ?? null, next: Infinity };
      this.prWanted.add(pk);
    }
    if (!this.prWanted.size || this.prAsking) return;
    this.prAsking = true;
    cx.spawn(async (cx) => {
      while (this.prWanted.size) {
        const pk = this.prWanted.values().next().value;
        this.prWanted.delete(pk);
        await this.askPr(pk);
        cx.notify();
      }
      this.prAsking = false;
    });
  }

  async askPr(pk) {
    const [repo] = JSON.parse(pk);
    const { on, cwd } = this.prAt[pk];
    const was = this.prs[pk]?.pr ?? null;
    try {
      if (!(repo in this.origins)) this.origins[repo] = await origin(cwd, on);
      if (!onGitHub(this.origins[repo])) return void (this.prs[pk] = { pr: null, next: Infinity });
      const r = await lookup(cwd, on);
      const pr = r.unknown ? was : r.pr ?? null;
      this.prs[pk] = { pr, next: Date.now() + nextDelay(pr, window()?.active) };
    } catch {
      // The machine is away: keep what was shown, ask again later.
      this.prs[pk] = { pr: was, next: Date.now() + nextDelay(null, false) };
    }
  }

  // --- Agents and other terminals ---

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

  // The drawn live children of `addr`, depth first: a child's own children
  // only while its fold is open or easing. Each has the tree lines in front
  // of it and `chain`, the folds it is drawn inside, outermost first.
  subs(addr, chain = [addr], lead = []) {
    const kids = this.kids.get(addr) ?? [];
    return kids.flatMap((k, i) => {
      const last = i === kids.length - 1;
      const open = this.opened.has(k.address) || this.motion.has(`ag-${k.address}`);
      return [
        { t: k, lines: [...lead, last ? "└" : "├"], chain },
        ...(open ? this.subs(k.address, [...chain, k.address], [...lead, last ? "" : "│"]) : []),
      ];
    });
  }

  // Every live terminal under `addr`, drawn or not, depth first, each once
  // (`seen`: those already met, so a loop of parents ends).
  below(addr, seen = new Set([addr])) {
    const kids = (this.kids.get(addr) ?? []).filter((k) => !seen.has(k.address));
    for (const k of kids) seen.add(k.address);
    return kids.flatMap((k) => [k, ...this.below(k.address, seen)]);
  }

  // The most urgent state of `own` and of `all`, the terminals under `addr`.
  subtree(own, addr, all = this.below(addr)) {
    return top([own, ...all.map((k) => kidStatus(k, this.listed))]);
  }

  // Reads agents() and terminals() once for a render: `kids` (each
  // terminal's live children), `under` (the terminals drawn under a parent),
  // `tops` (the agents with a row of their own), `shellTops` (the panes of
  // shells with a row of their own and children), `byPane` (every agent by its
  // pane) and each top row's urgency (its own state or a child's, whichever
  // is more urgent).
  readAgents(now) {
    const list = agents(), all = terminals();
    this.all = all;
    this.listed = new Map(list.map((a) => [a.address, a.status]));
    this.terms = new Map(all.map((k) => [k.address, k]));
    this.kids = new Map();
    for (const k of all) {
      if (!k.parent || k.parent === k.address || k.state !== "live") continue;
      if (!this.kids.has(k.parent)) this.kids.set(k.parent, []);
      this.kids.get(k.parent).push(k);
    }
    this.track(list, now);
    this.warn(list, all);
    // A live child is drawn under its parent only, when that parent is drawn:
    // it has a pane, or is under one that does.
    this.under = new Set();
    const anchored = this.ps.filter((p) => p.terminal).map((p) => p.terminal);
    for (const addr of anchored) {
      for (const k of this.kids.get(addr) ?? []) {
        if (this.under.has(k.address)) continue;
        this.under.add(k.address);
        anchored.push(k.address);
      }
    }
    this.urgency = new Map(list.map((a) => [a.address, this.subtree(a.status, a.address)]));
    this.tops = list.filter((a) => !this.under.has(a.address));
    this.topSet = new Set(this.tops.map((a) => a.address));
    this.byPane = new Map(list.map((a) => [a.pane, a]));
    this.shellTops = this.ps.filter((p) => p.terminal && !this.byPane.has(p.pane) && !this.under.has(p.terminal) && this.kids.has(p.terminal));
    for (const p of this.shellTops) this.urgency.set(p.terminal, this.subtree(null, p.terminal));
    // An open fold is forgotten once nothing is under it or its terminal has
    // gone, so the next children start folded. A machine's terminals are
    // listed only while its layout is ready, and another machine's only
    // while it is connected too; even then, a ready layout doesn't mean
    // terminals() is complete (at app start it can lag behind the layout).
    // So a fold is forgotten only once it has been seen with children while
    // its machine was listed; one never seen so is kept.
    let pruned = false;
    for (const addr of this.opened) {
      const m = machineOf(addr);
      const layout = machines().find((k) => (k.name ?? null) === m)?.layout;
      const listedThere = layout === "ready" && (!m || this.machines.some((k) => k.name === m && k.state === "connected"));
      if (!listedThere) this.hadKids.delete(addr);
      else if (this.kids.has(addr)) this.hadKids.add(addr);
      else if (this.hadKids.has(addr)) {
        this.opened.delete(addr);
        this.hadKids.delete(addr);
        pruned = true;
      }
    }
    if (pruned) localStorage.setItem("agents.open", JSON.stringify([...this.opened]));
  }

  // Stamps when each shell pane's front program changed: a running command's
  // row counts from then.
  readShells(now) {
    const seen = new Set();
    for (const p of this.ps) {
      if (!p.terminal || this.byPane.has(p.pane)) continue;
      seen.add(p.pane);
      const what = p.program?.shell ? null : `${p.program?.key ?? ""}\0${p.title}`;
      if (this.ran[p.pane]?.what !== what) this.ran[p.pane] = { what, at: now };
    }
    for (const pane of Object.keys(this.ran)) if (!seen.has(pane)) delete this.ran[pane];
  }

  // Folds or unfolds a space (`sp-<id>`) or a terminal's children
  // (`ag-<address>`), eased.
  toggle(id, cx) {
    let open;
    if (id.startsWith("ag-")) {
      const addr = id.slice(3);
      open = !this.opened.has(addr);
      open ? this.opened.add(addr) : this.opened.delete(addr);
      // A fold whose terminal ended while the app was closed is never seen
      // to end, so only the 100 opened last are kept.
      if (this.opened.size > 100) this.opened.delete(this.opened.values().next().value);
      localStorage.setItem("agents.open", JSON.stringify([...this.opened]));
    } else {
      open = this.closed.has(id);
      open ? this.closed.delete(id) : this.closed.add(id);
      localStorage.setItem("folded", JSON.stringify([...this.closed]));
    }
    this.ease(id, open, cx);
    cx.notify();
  }

  // Eases `group`'s rows open or shut: for one frame they are drawn at the
  // height they start from, then GPUI's own transition runs to the other end.
  // A group shutting keeps its rows drawn until the ease is over. Folding
  // again midway turns the ease round from where it is.
  ease(group, open, cx) {
    const mo = { open, step: this.motion.get(group)?.step ?? 0 };
    this.motion.set(group, mo);
    if (!mo.step) cx.timer.after(16, (cx) => { mo.step = 1; cx.notify(); });
    cx.timer.after(SLIDE + 60, (cx) => {
      if (this.motion.get(group) !== mo) return;
      this.motion.delete(group);
      cx.notify();
    });
  }

  // Focuses the next agent in `status` after the focused one, opening the
  // machine and space it is in.
  goTo(status, cx) {
    const to = next(this.order.filter((o) => this.urgency.get(o.a.address) === status).map((o) => ({ ...o, focused: o.a.focused })));
    if (!to) return;
    if (this.folded.delete(to.machine)) localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
    if (this.closed.delete(to.space)) localStorage.setItem("folded", JSON.stringify([...this.closed]));
    this.reveal = to.a.address;
    // A shell's row stands for what is under it: go to the terminal in that
    // state where it has a pane of its own.
    const under = to.shell && this.below(to.a.address).find((k) => kidStatus(k, this.listed) === status && this.ps.some((p) => p.terminal === k.address));
    run("pane.focus", { pane: under ? this.ps.find((p) => p.terminal === under.address).pane : to.a.pane });
    cx.notify();
  }

  // What a folded machine or space shows for what is inside it: only while
  // something is going on or needs you. `small`: the rail's.
  marker(status, t, small = false) {
    if (status === "working") return svg("mods/space-tree/working.svg").size(small ? 9 : 12).flex_none().text_color(t.working).spin(900);
    if (status === "blocked" || status === "done") return div().size(small ? 5 : 7).flex_none().rounded(4).bg(t[status]);
    return null;
  }

  // The most urgent state among `spaces`, their agents and what their
  // shells started.
  rollup(list) {
    const ids = new Set(list.map((w) => w.id));
    const shells = this.shellTops.filter((p) => list.some((w) => this.panesOf(w).includes(p)));
    return top([...list.map((w) => w.status), ...this.tops.filter((a) => ids.has(a.space)).map((a) => this.urgency.get(a.address)),
      ...shells.map((p) => this.urgency.get(p.terminal))]);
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

  // --- Terminal rows ---

  // A terminal's row. Its program icon sits in a gutter on the left; beside
  // it, lines that are each dropped when they have nothing to say:
  //   1. its name (mono for a running command), then on the right its age and
  //      state, or a running command's time;
  //   2. where it works: the folder ("repo/sub", "~/notes"), and a kept-warm
  //      agent's cache time on the right;
  //   3. in a repo, under an elbow: main checkout or linked worktree, the
  //      branch, and on the right its pull request and running or failed checks;
  //   4. needing you, what it asks.
  // Needing you or done, it is boxed in that state's color (fill +14, border
  // +40). `o`: { id, pic, name, mono, quiet (name in muted), chips, side,
  // place ({ cwd, g } or null), warm, ask, peek (the address a click on the
  // question opens, when a child asks), tone ("blocked" | "done" | null),
  // shown, inside (the focused terminal is folded under it), click, menu
  // (right-click), tip }.
  row(t, o) {
    const mono = settings().font_family ?? "JetBrains Mono";
    const color = o.tone === "blocked" ? t.blocked : o.tone === "done" ? (t.done ?? t.dim) : null;
    const name = div().min_w(0).truncate().text_color(o.quiet ? t.muted : t.foreground)
      .when(o.mono, (el) => el.font_family(mono).text_size(12.5).font_medium())
      .when(!o.mono, (el) => el.text_size(14).font_semibold());
    const folder = o.place ? folderName(o.place.cwd, o.place.g) : null;
    const b = o.place ? badge(o.place.g) : null;
    const pr = b?.branch ? this.prs[JSON.stringify([o.place.g.repo, b.branch])]?.pr : null;
    return v_flex().id(o.id).relative().flex_none().rounded(8).text_color(t.muted).cursor_pointer()
      // The border takes 1 px of each side's padding.
      .when(Boolean(color), (el) => el.pl(32).pr(9).py(8).bg(color + "14").border_1().border_color(color + "40").hover((s) => s.bg(color + "24")))
      .when(!color, (el) => el.pl(33).pr(10).py(9).when(o.shown, (el) => el.bg(t.selected)).when(!o.shown, (el) => el.hover((s) => s.bg(t.hover))))
      .on_click(o.click)
      .when(Boolean(o.menu), (el) => el.on_mouse_down("right", (_e, cx) => {
        cx.stop_propagation();
        this.menuOf = o.id;
        cx.notify();
        o.menu();
      }))
      // No tooltip from its right-click until the pointer leaves the row: one
      // that comes up while the pointer lingers would cover the menu's top.
      .on_hover((over, cx) => {
        if (over || this.menuOf !== o.id) return;
        this.menuOf = null;
        cx.notify();
      })
      .when(Boolean(o.tip) && this.menuOf !== o.id, (el) => el.tooltip(o.tip))
      .when(Boolean(o.inside), (el) => el.child(div().absolute().left(2).top(10).bottom(10).w(2).rounded(1).bg(t.accent)))
      .child(div().absolute().left(color ? 9 : 10).top(color ? 11 : 12).size(14).child(o.pic ?? div()))
      .child(h_flex().h(20).gap(7).items_center().min_w(0)
        .child(name.child(o.name))
        .children(o.chips ?? [])
        .child(div().flex_1())
        .children(o.side ?? []))
      .when(Boolean(folder), (el) => el.child(h_flex().mt(2).h(17).gap(8).items_center().min_w(0)
        .child(this.folderText(t, folder, mono))
        .child(div().flex_1())
        .when(Boolean(o.warm), (el) => el.child(o.warm))))
      .when(Boolean(b), (el) => el.child(this.checkout(t, o.id, b, pr, mono)))
      .when(o.tone === "blocked", (el) => el.child(this.question(t, o.ask, mono, o.peek && `ask-${o.id}`, () => peekAgent(o.peek))));
  }

  // A folder name, its slashes in dim; inner folders give way first.
  folderText(t, name, mono) {
    const parts = shortFolder(name, FOLDER_CHARS).split("/");
    return h_flex().min_w(0).overflow_hidden().font_family(mono).text_size(12).text_color(t.muted)
      .children(parts.flatMap((part, i) => [
        ...(i ? [div().flex_none().text_color(t.dim).child("/")] : []),
        div().flex_none().child(part),
      ]));
  }

  // A row's checkout line (`b`, a lib/place.js badge(); `pr`, the branch's
  // pull request or null). A click copies the branch (the commit, detached)
  // and goes no further.
  checkout(t, id, b, pr, mono) {
    const linked = b.kind === "worktree";
    const text = b.branch ?? b.sha ?? "";
    return h_flex().id(`co-${id}`).relative().mt(1).h(17).pl(16).gap(6).items_center().min_w(0)
      .on_click((_e, cx) => {
        cx.stop_propagation();
        if (text) copy(text);
      })
      .tooltip(`${b.repo} · ${linked ? "a worktree" : "main checkout"}\nClick: copy ${text}`)
      .child(div().absolute().left(3).top(-1).w(8).h(9).border_l(1).border_b(1).border_color(t.dim).rounded_bl(5))
      .child(svg(`mods/space-tree/${linked ? "worktree" : "branch"}.svg`).size(12).flex_none().text_color(linked ? t.ansi5 : t.dim))
      .child(div().min_w(0).truncate().font_family(mono).text_size(11.5).text_color(b.branch && !b.quiet ? t.accent : t.dim)
        .child(b.branch ?? `@${b.sha ?? "detached"}`))
      .child(div().flex_1())
      .when(Boolean(pr), (el) => el.child(this.prDetail(t, pr)));
  }

  // A pull request on a checkout line: its number, the state spelled out
  // unless open, then checks that run or failed (passed ones say nothing).
  prDetail(t, pr) {
    const word = { draft: "draft", merged: "merged", closed: "closed" }[pr.state];
    const live = pr.state === "open" || pr.state === "draft";
    const ci = live ? (pr.checks.failed.length ? "failed" : pr.checks.running.length ? "running" : null) : null;
    return h_flex().flex_none().gap(4).items_center().text_size(11.5).text_color(t.muted)
      .child(svg(`mods/space-tree/${pr.state === "merged" ? "merge" : "pr"}.svg`).size(12).flex_none())
      .child(div().child(`#${pr.number}${word ? ` ${word}` : ""}`))
      .when(Boolean(ci), (el) => el
        .child(div().ml(2).mr(0).h(12).border_l(1).border_color(t.border))
        .child(div().child("CI"))
        .child(svg(`mods/space-tree/${ci === "failed" ? "ci-failed" : "ci"}.svg`).size(12).flex_none().text_color(ci === "failed" ? t.blocked : t.muted)));
  }

  // What an agent that needs you asks: a tool's name, then what it would
  // run in mono ("Bash: nix build …"); "Needs you" when it said nothing.
  // `id`: set when a click on it does `click` instead of the row's.
  question(t, ask, mono, id, click) {
    const m = ask?.match(/^([A-Za-z][\w ]*): (.+)$/);
    return h_flex().mt(4).h(18).gap(4).items_center().min_w(0).overflow_hidden().text_size(12).font_medium().text_color(t.blocked)
      .when(Boolean(id), (el) => el.id(id).on_click((_e, cx) => { cx.stop_propagation(); click(); }))
      .when(!m, (el) => el.child(div().min_w(0).truncate().child(ask || "Needs you")))
      .when(Boolean(m), (el) => el
        .child(div().flex_none().child(m?.[1] ?? ""))
        .child(div().min_w(0).truncate().font_family(mono).text_size(11.5).font_weight(400).text_color(t.foreground).child(m?.[2] ?? "")));
  }

  // Where `key` (a placeKey()) works, as a row's `place`; null when unknown.
  placeOf(key) {
    return key ? { cwd: JSON.parse(key)[1], g: this.git[key] ?? null } : null;
  }

  // A parent row's fold, `own` its own state (null for a shell): `chips`,
  // the chevron that follows its name; folded, `pill`, how many children
  // it has in place of its state mark, `state`, the most urgent under it,
  // `kid`, the first hidden child that needs you, and `inside`, whether the
  // focused terminal is hidden under it. Open, or with no children, its
  // state is its own: drawn children show theirs.
  fold(t, addr, own) {
    const kids = this.kids.get(addr) ?? [];
    const key = `ag-${addr}`;
    const open = this.opened.has(addr);
    const chips = kids.length ? [div().id(`fold-${key}`).flex_none().flex().items_center()
      .on_click((_e, cx) => { cx.stop_propagation(); this.toggle(key, cx); })
      .child(this.chevron(open, t))] : [];
    if (open || !kids.length) return { chips, pill: null, state: own, kid: null, inside: false };
    const all = this.below(addr);
    const state = this.subtree(own, addr, all);
    const needs = all.filter((k) => kidStatus(k, this.listed) === "blocked");
    const f = focused()?.agent;
    return { chips, pill: this.countPill(t, addr, state, kids.length, all.length, needs.length), state,
      kid: state === "blocked" && own !== "blocked" ? needs[0] : null, inside: Boolean(f) && all.some((k) => k.address === f) };
  }

  // A folded row's count of its direct children, in place of its state
  // mark, in the color of `status`, the most urgent under it; quiet when
  // that is idle. `all`: how many are under it at any depth, `needs`: how
  // many of those need you. A click unfolds it.
  countPill(t, address, status, n, all, needs) {
    const loud = status === "blocked" || status === "done" || status === "working";
    const color = status === "done" ? (t.done ?? t.dim) : t[status];
    const tip = [`${n} ${n === 1 ? "child" : "children"}`, all > n ? `${all} in all` : "", needs ? `${needs} need${needs === 1 ? "s" : ""} you` : ""];
    return div().id(`count-${address}`).flex_none().px(6).h(18).rounded(5).flex().items_center()
      .bg(loud ? color + "26" : t.hover).text_size(10.5).font_semibold().text_color(loud ? color : t.muted)
      .on_click((_e, cx) => { cx.stop_propagation(); this.toggle(`ag-${address}`, cx); })
      .tooltip(tip.filter(Boolean).join(" · ")).child(n > 99 ? "99+" : String(n));
  }

  // What `kid`, a hidden child that needs you, asks, as the question of the
  // row it is folded under: "<its name>: <what it asks>", or "<its name>:
  // error" when it failed saying nothing; null when it said nothing.
  asked(kid) {
    const ask = kid.labels?.["agent.ask"] || ((this.listed.get(kid.address) ?? kid.status) === "error" ? "error" : null);
    return ask ? `${kid.labels?.[NAME] || kid.name || "Sub-agent"}: ${ask}` : null;
  }

  // `row`, the row of terminal `addr`, then its children's rows while its
  // fold is open or easing: each { el, sub (its subs() entry) }.
  family(t, addr, row, now) {
    const open = this.opened.has(addr) || this.motion.has(`ag-${addr}`);
    return [{ el: row }, ...(open ? this.subs(addr).map((s) => ({ el: this.subRow(t, s, now), sub: s })) : [])];
  }

  // An agent's row (`a`, in pane `p`) and its children's rows (family()).
  agentRows(t, a, p, now, cx) {
    const key = `ag-${a.address}`;
    const term = this.terms.get(a.address);
    const labels = term?.labels;
    const name = agentName(a, term);
    const inside = parseSubagents(labels).length;
    const fold = this.fold(t, a.address, a.status);
    const state = fold.state;
    const when = this.changed[a.address]?.at;
    const { latest, outdated, session } = agentVersion(a.app, a.address, labels, cx);
    const restart = outdated && session ? { app: a.app, latest, session } : null;
    const place = this.placeOf(this.paneKey(p));
    const chips = [
      ...fold.chips,
      ...(inside > 0 ? [h_flex().id(`inner-${a.address}`).flex_none().h(16).px(5).gap(3).items_center().rounded(4)
        .bg(t.hover).text_size(10.5).text_color(t.muted)
        .child(svg("mods/space-tree/subagents.svg").size(10).flex_none())
        .child(String(inside))] : []),
    ];
    const row = this.row(t, {
      id: key, pic: icon(a.program, 14, t.muted), name, quiet: state === "idle" && !a.focused, chips,
      side: [div().flex_none().text_size(11.5).text_color(t.muted).child(when ? duration(now - when) : ""), fold.pill ?? stateMark(t, state)],
      place, warm: this.warmth(t, state, labels, now),
      ask: fold.kid ? this.asked(fold.kid) : labels?.["agent.ask"] ?? null,
      peek: fold.kid?.address,
      tone: state === "blocked" || state === "done" ? state : null,
      shown: a.focused, inside: fold.inside,
      click: () => run("pane.focus", { pane: a.pane }),
      menu: () => this.agentMenu(a, restart),
      tip: this.details(name, labels, now, outdated, latest, isClaude(a)),
    });
    return this.family(t, a.address, row, now);
  }

  // On a kept-warm agent's folder line, the cache time left; an agent whose
  // cache is about to go cold says so in orange there instead.
  warmth(t, urgency, labels, now) {
    const left = Math.floor((parseInt(labels?.["agent.cache_until"], 10) * 1000 - now) / 60000);
    const time = Number.isNaN(left) || left < 0 ? null : left < 1 ? "<1m" : `${left}m`;
    if (labels?.[KEEP]) {
      return h_flex().flex_none().gap(4).items_center().text_size(11.5).text_color(t.muted)
        .child(svg("mods/space-tree/warm.svg").size(12).flex_none().text_color(t.ansi2))
        .when(Boolean(time), (el) => el.child(div().child(`Cache ${time}`)));
    }
    if (cacheExpiring(urgency, labels, now)) {
      return h_flex().flex_none().gap(3).items_center().text_size(11.5).text_color(ORANGE)
        .child(svg("mods/workspace-chrome/clock.svg").size(11).flex_none())
        .child(div().child(time ?? ""));
    }
    return null;
  }

  // A shell or a full-screen program in pane `p`. A shell at its prompt is
  // quiet; one running a command shows the command in mono and how long it
  // has run. Shells have no agent state: folded, one shows its children's.
  shellRow(t, p, now) {
    const term = this.terms.get(p.terminal);
    const fold = this.fold(t, p.terminal, null);
    const front = !p.program?.shell;
    const full = front && p.scroll === null;
    const running = front && !full;
    // A program that set no title of its own has its terminal's address as one.
    const title = p.title && p.title !== p.terminal.split("/").pop() ? p.title : null;
    const name = p.name || (full ? p.program?.name || title : running ? title || p.program?.name : paneName(p, term)) || "shell";
    const since = this.ran[p.pane]?.at;
    return this.row(t, {
      id: `pane-${p.pane}`, pic: icon(p.program, 14, t.muted), name, mono: running && !p.name, quiet: !front && !p.focused, chips: fold.chips,
      side: [...(running && since ? [div().flex_none().text_size(11.5).text_color(t.muted).child(duration(now - since)),
        svg("mods/space-tree/timer.svg").size(14).flex_none().text_color(t.muted)] : []), ...(fold.pill ? [fold.pill] : [])],
      place: this.placeOf(this.paneKey(p)),
      ask: fold.kid ? this.asked(fold.kid) : null, peek: fold.kid?.address,
      tone: fold.state === "blocked" ? "blocked" : null,
      shown: p.focused, inside: fold.inside,
      click: () => run("pane.focus", { pane: p.pane }),
      tip: [name, title && title !== name ? title : "", "Right-click the pane for options"].filter(Boolean).join("\n"),
    });
  }

  // A sub-agent, indented under its parent with a connector. Its folder and
  // checkout lines show only where it works elsewhere than its parent. It
  // folds its own children as a top row does; needing you, it is boxed.
  subRow(t, s, now) {
    const k = s.t;
    const on = k.address === focused()?.agent;
    const own = kidStatus(k, this.listed);
    const fold = this.fold(t, k.address, own);
    const status = fold.state;
    const key = this.keyOf(k.address);
    const same = key === this.keyOf(k.parent);
    const warm = Boolean(k.labels?.[KEEP]);
    const flame = warm ? svg("mods/space-tree/warm.svg").size(12).flex_none().text_color(t.ansi2) : null;
    const row = this.row(t, {
      id: `sub-${k.address}`, pic: icon(k.program, 14, t.muted),
      name: k.labels?.[NAME] || k.name || k.template || k.program?.name || k.address, quiet: status === "idle" && !on, chips: fold.chips,
      side: [...(same && flame ? [flame] : []), fold.pill ?? stateMark(t, status)],
      place: same ? null : this.placeOf(key), warm: same ? null : flame,
      ask: fold.kid ? this.asked(fold.kid) : k.labels?.["agent.ask"] ?? null, peek: fold.kid?.address,
      tone: status === "blocked" ? "blocked" : null,
      shown: on, inside: fold.inside,
      click: () => peekAgent(k.address),
      menu: () => this.subMenu(k),
    });
    const last = s.lines[s.lines.length - 1] === "└";
    return div().flex_none().relative().ml(23 * s.lines.length)
      .child(div().absolute().left(-6).top(-2).w(11).h(20).border_l(1).border_b(1).border_color(t.border).rounded_bl(7))
      .when(!last, (el) => el.child(div().absolute().left(-6).top(13).bottom(0).w(1).bg(t.border)))
      .child(row);
  }

  // A space's terminal panes, in tab then pane order.
  panesOf(w) {
    const order = new Map((w.tabs ?? []).map((c, i) => [c.id, i]));
    return this.ps.filter((p) => p.terminal && order.has(p.tab)).sort((a, b) => order.get(a.tab) - order.get(b.tab));
  }

  // --- Spaces and machines ---

  // Makes `el` a row that can be dragged onto the rows that accept it
  // (lib/tree.js): `d` describes it, `n` is its place among the rows drawn,
  // `click` what a press without a move does.
  draggable(el, d, n, click, t) {
    const me = d.id;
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
    for (const move of drop(sp.filter(on).map((s) => s.id), from.id, to.id, sp.findIndex(on))) run("space.move", move);
  }

  // `w`'s color with `letter` on it; `away`: its machine isn't connected.
  avatar(w, letter, t, away) {
    return h_flex().size(16).flex_none().rounded(4).bg(spaceColor(w.id, t)).items_center().justify_center().text_size(9.5).font_bold().text_color("#ffffff")
      .when(away, (el) => el.opacity(0.45)).child([...letter][0]?.toUpperCase() ?? "?");
  }

  chevron(open, t) {
    return svg(`mods/workspace-chrome/chevron-${open ? "down" : "right"}.svg`).size(12).flex_none().text_color(t.dim);
  }

  hover(el, key) {
    return el.on_hover((over, cx) => {
      if (over) this.hovered = key;
      else if (this.hovered === key) this.hovered = null;
      cx.notify();
    });
  }

  // A space: its fold chevron, color, name and how many terminals it has;
  // folded, the most urgent state inside. `n`: its place among the rows
  // drawn, for drags. `away`: its machine isn't connected.
  spaceRow(t, w, m, n, count, away) {
    const key = `sp-${w.id}`;
    const open = !this.closed.has(key);
    const mark = open || away ? null : this.marker(this.rollup([w]), t);
    const row = h_flex().id(`space-${w.id}`).h(32).flex_none().pl(2).pr(12).gap(8).items_center().rounded(8)
      .when(w.active, (el) => el.bg(t.selected))
      .when(!w.active, (el) => el.hover((s) => s.bg(t.hover)))
      .on_mouse_down("right", () => this.spaceMenu(w))
      .child(div().id(`fold-${w.id}`).flex_none().flex().items_center()
        .on_mouse_down("left", (_e, cx) => { cx.stop_propagation(); this.toggle(key, cx); })
        .child(this.chevron(open, t)))
      .child(this.avatar(w, w.name, t, away))
      .child(div().flex_1().min_w(0).truncate().text_size(13).font_medium().text_color(away ? t.dim : t.foreground).child(w.name))
      .when(Boolean(mark), (el) => el.child(mark))
      .child(div().flex_none().text_size(11).text_color(t.dim).child(String(count)));
    return this.draggable(row, { machine: m, id: w.id }, n, () => run("space.select", { id: w.id }), t);
  }

  spaceMenu(w) {
    // A popup is as tall as its items; height is only the most.
    openOverlay({ mod: "space-menu", kind: "popup", width: 220, height: 90, props: { tab: "space", target: { id: w.id } } });
  }

  foldMachine(m, cx) {
    const open = this.folded.has(m);
    open ? this.folded.delete(m) : this.folded.add(m);
    localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
    this.ease(`machine-${m ?? "local"}`, open, cx);
    cx.notify();
  }

  // How machine `m` is connected, as its row says it: { icon (a space-tree
  // svg) or dot (a color), color, text }.
  connection(m, machine, t) {
    if (!m) return { icon: "home", color: t.accent, text: "This computer" };
    const state = machine?.state ?? "asleep";
    if (state === "connected") {
      return machines().find((k) => k.name === m)?.layout === "loading"
        ? { icon: "layout", color: t.muted, text: "Loading layout" }
        : { dot: t.ansi2, color: t.muted, text: "Connected" };
    }
    if (state === "connecting") return { icon: "working", color: t.muted, text: "Connecting" };
    if (state === "asleep") return { icon: "moon", color: t.muted, text: "Asleep" };
    if (state === "unreachable") return { icon: "offline", color: t.blocked, text: "Unreachable" };
    if (state === "needs_login") return { icon: "lock", color: t.ansi3, text: "Needs login" };
    const text = state.replace(/_/g, " ");
    return { dot: t.dim, color: t.muted, text: text[0].toUpperCase() + text.slice(1) };
  }

  // Machine `m`'s CPU and RAM meters, which stand in for its connection while
  // it is connected with a sample under metrics.GONE old; null otherwise. A
  // stale sample is all dim, with no levels.
  meter(m, machine, t) {
    const r = this.metrics[m ?? "local"];
    const when = metrics.age(r, Date.now());
    if (m && (machine?.state !== "connected" || machines().find((k) => k.name === m)?.layout === "loading")) return null;
    if (when !== "fresh" && when !== "stale") return null;
    const f = metrics.figures(r);
    const color = (lvl) => (when === "stale" ? t.dim : lvl === "critical" ? t.blocked : lvl === "caution" ? t.ansi3 : t.muted);
    const line = (label, pct, lvl) => h_flex().h(14).gap(4).items_center()
      .child(div().w(26).text_size(9.5).font_semibold().text_color(t.dim).child(label))
      .child(div().w(28).h(3).rounded(2).bg(t.border)
        .child(div().h_full().rounded(2).w(Math.round((28 * Math.min(pct ?? 0, 100)) / 100)).bg(color(lvl))))
      .child(h_flex().ml(2).w(26).justify_end().text_size(11).text_color(color(lvl))
        .when(lvl === "critical" && when === "fresh", (el) => el.font_semibold())
        .child(metrics.percent(pct)));
    return v_flex().flex_none().gap(4)
      .child(line("CPU", f.cpu, metrics.level("cpu", f.cpuMean ?? 0)))
      .child(line("RAM", f.ram, metrics.level("ram", f.ram, f.pressure)));
  }

  // The tooltip on machine `m`'s connection or meters. `c`: its connection().
  statusTip(m, machine, c) {
    return metrics.tooltip({ label: hostOf(m ?? this.local).label ?? "This computer", status: c.text, r: this.metrics[m ?? "local"],
      machine: m ? machine ?? null : null, version: m ? machine?.version ?? null : this.version ?? null, now: Date.now() });
  }

  // A machine: an open heading over a full-width rule, the one row in the
  // tree with no box, so it never reads as one of its spaces' cards. A
  // drawing of it, its name over its OS and how many spaces, its connection
  // on the right, then the fold chevron. On hover, + makes a space there;
  // folded, the most urgent state inside follows the name. `list`: its
  // spaces. `pinned`: the copy held at the top, on the sidebar's own colour.
  machineRow(m, machine, connected, folded, list, t, pinned = false) {
    const host = hostOf(m ?? this.local);
    const key = `${pinned ? "pin-" : ""}${m ?? "local"}`;
    const shown = this.hovered === `machine-${key}`;
    const c = this.connection(m, machine, t);
    const mark = folded && connected ? this.marker(this.rollup(list), t) : null;
    const n = list.length;
    const row = h_flex().id(`machine-${key}`).flex_none().pt(6).pb(8).pl(4).pr(8).gap(10).items_center().cursor_pointer()
      .border_b(1).border_color(t.border)
      .when(pinned, (el) => el.bg(t.chrome))
      .on_click((_e, cx) => this.foldMachine(m, cx))
      .child(svg(`mods/space-tree/${host.drawing ?? host.device}.svg`).size(32).flex_none()
        .text_color(!m ? t.accent : connected ? t.foreground : t.muted))
      .child(v_flex().flex_1().min_w(0)
        .child(h_flex().gap(6).items_center().min_w(0)
          .child(div().min_w(0).truncate().text_size(15).font_semibold().text_color(connected ? t.foreground : t.muted).child(host.label ?? "This computer"))
          .when(Boolean(mark), (el) => el.child(div().size(14).flex_none().flex().items_center().justify_center().child(mark))))
        .child(h_flex().gap(6).items_center().min_w(0).text_size(11.5).text_color(t.muted)
          .when(Boolean(host.os), (el) => el.child(div().flex_none().child(host.os))
            .child(div().size(2).flex_none().rounded(1).bg(t.dim)))
          .child(div().flex_none().child(`${n} space${n === 1 ? "" : "s"}`))))
      .when(connected && shown, (el) => el.child(div().id(`machine-add-${key}`).size(24).flex_none().rounded(6).flex().items_center().justify_center()
        .text_color(t.foreground).hover((s) => s.bg(t.hover))
        .on_click((_e, cx) => { cx.stop_propagation(); this.newSpaceOn(m); })
        .child(svg("mods/workspace-chrome/plus.svg").size(16))))
      .child((this.meter(m, machine, t) ?? h_flex().flex_none().gap(5).items_center().text_size(12).text_color(c.color)
        .when(Boolean(c.dot), (el) => el.child(div().size(6).flex_none().rounded(3).bg(c.dot)))
        .when(Boolean(c.icon), (el) => el.child(svg(`mods/space-tree/${c.icon}.svg`).size(12).flex_none()))
        .child(div().child(c.text))).id(`machine-status-${key}`).tooltip(this.statusTip(m, machine, c)))
      .child(svg(`mods/workspace-chrome/chevron-${folded ? "right" : "down"}.svg`).size(12).flex_none().text_color(shown ? t.foreground : t.dim));
    return this.hover(row, `machine-${key}`);
  }

  // The heading of the machine whose spaces fill the top of the list, pinned
  // there once its own heading has scrolled away, and pushed up by the next
  // heading as that arrives: { band, y } or null. Row tops add up the rows'
  // content heights, which a fold's ease leaves alone (it resizes the box
  // around them).
  pinned() {
    // offset() can run a wheel step past the end; the list itself stops there.
    const end = this.scroll.content_size().height - this.scroll.viewport_size().height;
    const y = Math.min(this.scroll.offset().y, Math.max(0, end));
    const tall = (i) => this.natural[`m:${this.keys[i]}`] ?? 0;
    let at = 0, pin = null, next = null;
    const tops = this.keys.map((_key, i) => {
      const top = at;
      at += tall(i);
      return top;
    });
    for (const b of this.bands) {
      if (tops[b.at] < y - 0.5) pin = b;
      else if (pin && !next) next = b;
    }
    if (!pin) return null;
    const push = next ? Math.min(0, tops[next.at] - y - tall(pin.at)) : 0;
    return { band: pin, y: push };
  }

  // The rail's machine: its drawing on a filled 32 px tile (this computer's
  // in accent), its OS under it when another machine shares the drawing, and
  // folded, the most urgent state inside on its corner.
  railMachine(m, machine, connected, folded, list, t) {
    const host = hostOf(m ?? this.local);
    const c = this.connection(m, machine, t);
    const mark = folded && connected ? this.marker(this.rollup(list), t, true) : null;
    return h_flex().id(`machine-${m ?? "local"}`).h(36).flex_none().items_center().justify_center()
      .child(v_flex().id(`rail-${m ?? "local"}`).relative().size(32).rounded(8).gap(1).items_center().justify_center().cursor_pointer()
        .bg(t.background)
        .hover((s) => s.bg(t.raised))
        .on_click((_e, cx) => this.foldMachine(m, cx))
        .tooltip([`${host.label ?? "This computer"}\n${[host.os, `${list.length} space${list.length === 1 ? "" : "s"}`, c.text].filter(Boolean).join(" · ")}`,
          ...this.statusTip(m, machine, c).split("\n").slice(1)].join("\n"))
        .child(svg(`mods/space-tree/${host.drawing ?? host.device}.svg`).size(13).flex_none()
          .text_color(!m ? t.accent : connected ? t.foreground : t.muted))
        .when(SHARED.has(host.drawing) && Boolean(host.os), (el) => el.child(div().text_size(9).font_medium().text_color(t.muted).child(host.os)))
        .when(Boolean(mark), (el) => el.child(div().absolute().right(1).top(1).child(mark)))
        .when(metrics.critical(this.metrics[m ?? "local"], Date.now()), (el) => el.child(div().absolute().right(1).bottom(1).size(6).rounded(3).bg(t.blocked))));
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

  // The New space dialog for machine `m`, its folder field starting where
  // the focused terminal works when that is on `m`, else at home.
  newSpaceOn(m) {
    const p = this.ps.find((x) => x.focused && x.terminal);
    const here = p && machineOf(p.terminal) === m ? paneCwd(p, this.labelsOf(p.terminal)) : null;
    openNewSpace(m, tilde(here));
  }

  // --- Rows ---

  // Every row, flat: one scroll area whose direct children can be scrolled to.
  // Also sets `order`: the agents top to bottom, each with the machine and
  // space it is under and the row it is at (its space's or machine's while
  // that is folded).
  rows(t, collapsed, now, cx) {
    const sp = spaces();
    this.order = [];
    const remote = [...new Set([...sp.map((w) => w.machine).filter(Boolean), ...this.machines.map((m) => m.name)])].sort();
    const loading = (m) => {
      const layout = machines().find((k) => k.name === m)?.layout;
      return layout === "loading" || (!layout && this.machines.some((k) => k.name === m && k.state === "connected"));
    };
    const loadingRow = (m) => div().id(`machine-loading-${m ?? "local"}`).h(28).flex_none().px(8).text_size(12).text_color(t.dim).child(collapsed ? "…" : "Loading…");
    const emptyRow = (m) => h_flex().id(`machine-new-${m ?? "local"}`).h(28).flex_none().px(8).gap(7).items_center().rounded(7)
      .text_size(12).text_color(t.dim).hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click(() => this.newSpaceOn(m))
      .child(svg("mods/workspace-chrome/plus.svg").size(12)).when(!collapsed, (el) => el.child("New space there"));
    // `el` easing with the fold of `group`, while that group is in
    // this.motion: its height runs between 0 and its content's last drawn
    // height, kept under `key`. A row never drawn before opens from a frame
    // drawn shut with its content laid out under it, which measures it; one
    // that comes once the ease has started only fades. `at`:
    // where the row starts in the group, `total`: the group's height. The
    // rows go one after another, each for its share of the height, so the
    // group's edge moves as one: down opening, up shutting, easing out over
    // SLIDE. (Rows shrinking all at once would each clip their own top into
    // view, like blinds.) The two boxes are there either way, so the ids
    // inside keep their paths.
    const slide = (el, key, group, at = 0, total = 0) => {
      const box = div().id(`slide-${key}`).flex_none();
      // on_size_change is in window px; .h() and offset() are in the px a script writes.
      const inner = div().id(`fit-${key}`).flex_none().on_size_change((size) => { this.natural[key] = size.height / (settings().zoom || 1); }).child(el);
      const mo = group && this.motion.get(group);
      if (!mo) return box.child(inner);
      const shown = mo.open === Boolean(mo.step);
      const full = this.natural[key];
      const measure = full === undefined && mo.open && !mo.step;
      const len = full ?? 0;
      // The time the edge, easing out, reaches `d` of the way.
      const when = (d) => SLIDE * (1 - Math.sqrt(1 - Math.min(1, d / total)));
      const gone = mo.open ? at : total - at - len;
      const policy = total ? { duration: Math.max(1, when(gone + len) - when(gone)), delay: when(gone), easing: "linear" } : SLIDE;
      return box.opacity(shown ? 1 : 0).transition("opacity", policy)
        .when(full !== undefined || measure, (b) => b.h(shown ? full : 0).overflow_hidden().transition("height", policy))
        .child(inner);
    };
    // A space's rows make one card in its colour, faint enough that a red
    // or purple box inside still reads as attention: `color`, the space's;
    // `first` and `last`, the card's ends; `wrap`, around the padded row, so
    // a space's fold eases the padding with it. One element per row, so the
    // list stays flat for scroll_to_item.
    const piece = (el, color, first, last, wrap = (c) => c) => div().flex_none().px(4).bg(color + "0d").border_l(1).border_r(1).border_color(color + "30")
      .when(first, (d) => d.rounded_t(10).border_t(1))
      .when(last, (d) => d.rounded_b(10).border_b(1))
      .child(wrap(div().pt(first ? 4 : 0).pb(last ? 4 : 2).child(el)));
    const out = [];
    const keys = []; // out[i]'s key, stable while the row is drawn
    const groups = []; // the machine fold out[i] eases with, if any
    const push = (key, el, group = null) => {
      out.push(el);
      keys.push(key);
      groups.push(group);
    };
    this.bands = [];
    // Notes every agent in `order`, whether drawn or not, and every shell
    // with children (`shell`), which stands for the agents under it.
    const note = (m, w, draw) => {
      for (const p of this.panesOf(w)) {
        const a = this.byPane.get(p.pane);
        const at = draw ? out.length : out.length - 1;
        if (a && this.topSet.has(a.address)) this.order.push({ a, machine: m, space: `sp-${w.id}`, at });
        // A shell has focus, for the chips, while any terminal under it does.
        else if (this.shellTops.includes(p)) this.order.push({ a: { address: p.terminal, pane: p.pane,
          focused: p.focused || this.below(p.terminal).some((k) => this.ps.some((q) => q.terminal === k.address && q.focused)) }, shell: true, machine: m, space: `sp-${w.id}`, at });
      }
    };
    const listed = sp.map((w, i) => ({ w, i }));
    // The rail keeps the shipped flat list.
    if (collapsed && !remote.length) {
      for (const { w } of listed) note(null, w, false);
      return loading(null) && !listed.length ? [loadingRow(null)] : listed.map((r) => this.compact(r, t));
    }
    let n = 0;
    for (const m of [null, ...remote]) {
      const mk = m ?? "local";
      const mg = `machine-${mk}`;
      const mine = listed.filter((r) => (r.w.machine ?? null) === m);
      const machine = this.machines.find((k) => k.name === m);
      const connected = !m || machine?.state === "connected";
      const folded = this.folded.has(m);
      const hidden = folded && !this.motion.has(mg);
      if (collapsed) {
        push(`rail-${mk}`, this.railMachine(m, machine, connected, folded, mine.map((r) => r.w), t));
        for (const { w } of mine) note(m, w, false);
        if (hidden) continue;
        if (!mine.length) push(`empty-${mk}`, loading(m) ? loadingRow(m) : emptyRow(m), mg);
        for (const r of mine) push(`compact-${r.w.id}`, this.compact(r, t), mg);
        continue;
      }
      if (out.length) push(`gap-${mk}`, div().flex_none().h(18));
      this.bands.push({ at: out.length, m, machine, connected, folded, list: mine.map((r) => r.w) });
      push(mg, this.machineRow(m, machine, connected, folded, mine.map((r) => r.w), t));
      if (!hidden && !mine.length) push(`empty-${mk}`, loading(m) ? loadingRow(m) : emptyRow(m), mg);
      for (const { w } of mine) {
        const id = `sp-${w.id}`;
        const open = !this.closed.has(id) || this.motion.has(id);
        // A child kept as a pane is drawn under its parent.
        const ps = this.panesOf(w).filter((p) => !this.under.has(p.terminal));
        // A machine that is away keeps its spaces, dimmed, without terminals.
        const draw = !hidden && open && connected;
        if (hidden) {
          note(m, w, false);
          continue;
        }
        const color = spaceColor(w.id, t);
        const rows = draw ? ps.flatMap((p) => {
          const a = this.byPane.get(p.pane);
          const els = a ? this.agentRows(t, a, p, now, cx) : this.family(t, p.terminal, this.shellRow(t, p, now), now);
          // A child's key has its address, so its height stays its own as others come and go.
          return els.map(({ el, sub }) => ({ el, key: `${w.id}:${p.pane}${sub ? `:${sub.t.address}` : ""}`, chain: sub?.chain ?? [] }));
        }) : [];
        push(`gap-${w.id}`, div().flex_none().h(6), mg);
        push(id, piece(this.spaceRow(t, w, m, n++, ps.length, !connected), color, true, !rows.length), mg);
        note(m, w, draw);
        const fit = (r) => this.natural[`s:${r.key}`] ?? 0;
        const total = rows.reduce((sum, r) => sum + fit(r), 0);
        // A child row eases with every fold it is drawn inside, each a layer
        // inside the space's, outermost first: `a:<parent>|<row key>`.
        const fitIn = (a, r) => this.natural[`a:${a}|${r.key}`] ?? 0;
        const heights = {}, tops = {}; // a parent's fold's height; where its next row starts
        for (const r of rows) for (const a of r.chain) heights[a] = (heights[a] ?? 0) + fitIn(a, r);
        let at = 0;
        for (const [i, r] of rows.entries()) {
          const from = at;
          at += fit(r);
          const starts = r.chain.map((a) => {
            const start = tops[a] ?? 0;
            tops[a] = start + fitIn(a, r);
            return start;
          });
          const inner = (c) => r.chain.reduceRight((el, a, j) => slide(el, `a:${a}|${r.key}`, `ag-${a}`, starts[j], heights[a]), c);
          push(r.key, piece(r.el, color, false, i === rows.length - 1, (c) => slide(inner(c), `s:${r.key}`, id, from, total)), mg);
        }
      }
    }
    this.keys = keys;
    const heights = {}, starts = []; // a machine fold's height; where each of its rows starts
    keys.forEach((key, i) => {
      const g = groups[i];
      if (!g) return;
      starts[i] = heights[g] ?? 0;
      heights[g] = starts[i] + (this.natural[`m:${key}`] ?? 0);
    });
    return out.map((el, i) => slide(el, `m:${keys[i]}`, groups[i], starts[i], heights[groups[i]]));
  }

  render(cx) {
    const t = theme();
    if (props()?.end) return this.endDialog(t);
    if (props()?.rename) return this.renameDialog(t);
    if (props()?.newspace) return this.newSpaceDialog(t);
    if (props()?.menu) return this.menuPopup(t);
    this.ps = panes();
    this.drawn = Date.now();
    if (this.paused && window()?.visible) this.sample(cx);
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
    this.readAgents(now);
    this.readShells(now);
    const rows = this.rows(t, collapsed, now, cx);
    const pin = collapsed ? null : this.pinned();
    setAgentOrder(this.order.flatMap((o) => (o.shell ? this.below(o.a.address).filter((k) => this.listed.has(k.address)).map((k) => k.address) : [o.a.address])));
    // goTo opened the agent's machine and space, so its own row is drawn now.
    if (this.reveal) {
      const at = this.order.find((o) => o.a.address === this.reveal)?.at;
      if (at !== undefined) this.scroll.scroll_to_item(at);
      this.reveal = null;
    }
    const count = (status) => [...this.tops.map((a) => a.address), ...this.shellTops.map((p) => p.terminal)].filter((addr) => this.urgency.get(addr) === status).length;
    const chip = (status, n, text) => div().id(`chip-${status}`).flex_none().px(6).h(18).rounded(5).flex().items_center()
      .bg(t[status] + "26").text_size(10.5).font_semibold().text_color(t[status]).cursor_pointer()
      .hover((s) => s.bg(t[status] + "40"))
      .on_click((_e, cx) => this.goTo(status, cx)).child(`${n} ${text}`);
    const blocked = count("blocked"), done = count("done");
    const active = sp.find((s) => s.active);
    return v_flex().size_full().min_h(0).bg(t.chrome).text_size(13)
      .child(h_flex().h(31).flex_none().pl(16).pr(10).gap(8).items_center().text_size(11.5).text_color(t.dim)
        .when(collapsed, (el) => el.justify_center().px(0))
        .when(!collapsed, (el) => el.child(div().flex_1().child("Spaces"))
          .when(blocked > 0, (el) => el.child(chip("blocked", blocked, blocked === 1 ? "needs you" : "need you")))
          .when(done > 0, (el) => el.child(chip("done", done, "done"))))
        .child(div().id("space-new").size(26).flex_none().flex().items_center().justify_center().rounded(6).hover(s => s.bg(t.hover).text_color(t.foreground))
          .on_click(() => this.newSpaceOn(active?.machine ?? null)).child(svg("mods/workspace-chrome/plus.svg").size(14))))
      // overflow_hidden: the pinned heading, pushed up, goes under the header.
      .child(div().relative().flex_1().min_h(0).overflow_hidden()
        .child(v_flex().id("tree").size_full().px(collapsed ? 0 : 8).pb(14).overflow_y_scrollbar().mode("always").track_scroll(this.scroll)
          .on_mouse_up("left", (_e, cx) => { this.pressed = null; this.over = null; cx.notify(); })
          .on_scroll_wheel((_e, cx) => cx.notify())
          .children(rows))
        .when(Boolean(pin), (el) => el.child(div().id("pinned").absolute().top(pin.y).left(8).right(14)
          .child(this.machineRow(pin.band.m, pin.band.machine, pin.band.connected, pin.band.folded, pin.band.list, t, true)))))
      .when(collapsed, (el) => el.child(h_flex().h(28).flex_none().items_center().justify_center()
        .child(div().id("collapse").text_size(13).text_color(t.dim).hover((s) => s.text_color(t.foreground))
          .on_click(toggleSidebar).child("»"))));
  }
}
