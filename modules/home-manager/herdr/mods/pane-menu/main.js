// The terminal right-click menu of the workbench layout (its `terminal_menu`):
// the shipped `menu` mod's pane items, plus Rename (an agent's through
// lib/name.js, any other pane's with pane.rename); where the pane works in a
// git checkout, Worktree (the same popup as space-tree's agent menu) and Back
// to the default branch (the back-to-master dialog), acting on that checkout; for a
// Claude Code, Codex or opencode, Copy herdr context, whose second menu picks
// how much of herdr to tell it about (lib/context.js); Send to space, whose
// second menu picks one of this computer's other spaces (lib/send.js); Quit, with Close
// pane asking first in space-tree's dialog as Quit does; and splits that open a
// second menu choosing what runs in the new pane: a shell (the default, first
// and selected) or an agent installed on the pane's machine.
// Props from the app: { tab: "pane", target: { pane, terminal }, overlay }; the
// second menus get { context: { terminal, pane } }, { split: { direction, pane } },
// { send: { terminal } } (also opened from space-tree's agent menu) or
// { worktree: { terminal, shell } } (also opened from space-tree's agent
// menu): the checkouts of the terminal's repo under a field that filters
// them, a click starting another agent of its kind (a shell, for a shell) in
// one as a new tab in its space (lib/worktrees.js). The same mod draws New
// worktree's dialog, { create: { space, folder, on, repo, branch, argv } },
// which makes a checkout and opens it that way.

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex, InputState, Input, ScrollHandle } from "gpui-base";
import { run, props, closeOverlay, openOverlay, theme, keys, terminals, panes, knownAgents, shared, setShared, notify, exec, agents, spaces, machines, settings, readTextFile, appHome } from "herdr";
import { JOB, sendPlan, sendItem, closingNote, paneCount } from "./lib/send.js";
import { spaceColor } from "./lib/ui.js";
import { MENU_PROBE, sh, fields, backItem, lastLine } from "./lib/back.js";
import { paneCwd } from "./lib/place.js";
import { APPS, typeAtPrompt } from "./lib/agents.js";
import { LEVELS, contextPrompt, copy, others } from "./lib/context.js";
import { isClaude, renameValue, openRename, agentName } from "./lib/name.js";
import { endPlan, endHeight, quitHint } from "./lib/end.js";
import { WORKTREE_PROBE, DIRTY_PROBE, PROBE_MS, DIRTY_MS, CREATE, CREATE_MS, LIST_H, parseWorktrees, parseDirty, occupants, worktreeRows, matches, probeFailure,
  worktreeItem, worktreesDir, repoName, slug } from "./lib/worktrees.js";

// The agents each machine last reported, so the split menu fills at once
// while knownAgents() checks again.
const KNOWN = "pane-menu.agents";
const ROW = 31;
const SUB_ROW = 44;
// How long a worktree row's click waits on knownAgents() for the agent's
// command before it falls back to APPS' (s).
const KNOWN_WAIT = 3;

const machineOf = (address) => (address?.includes("/") ? address.split("/")[0] : null);

// An item is { label, icon, hint?, disabled?, act }; `icon` is a
// workspace-chrome name or a path; `sep` draws a line above it. `probe`:
// MENU_PROBE's fields for the pane's folder, null until known.
function paneItems(target, probe) {
  const all = terminals();
  const term = all.find((t) => t.address === target.terminal);
  const pane = panes().find((p) => p.pane === target.pane);
  const parent = term?.parent && all.find((t) => t.address === term.parent);
  const toProgram = term?.labels?.["herdr.right-click"] === "program";
  const agent = Boolean(term && APPS[pane?.app]);
  const blocked = pane?.status === "blocked";
  const space = spaces().find((s) => (s.tabs ?? []).some((c) => c.id === pane?.tab));
  const folder = pane ? paneCwd(pane, term?.labels) : null;
  const git = probe?.git === "yes" && space && folder;
  const back = git ? backItem(probe, space) : null;
  const split = (direction) => ({
    label: direction === "right" ? "Split right" : "Split down",
    icon: "panel-right",
    hint: "▸",
    act: () => openOverlay({ mod: "pane-menu", kind: "popup", width: 220, height: splitHeight(target.terminal), props: { split: { direction, pane: target.pane } } }),
  });
  return [
    ...(term && (pane?.app || pane?.program?.agent)
      ? [{ label: "Rename", icon: "square-pen", act: () => openRename(term.address, renameValue(pane, term), isClaude(pane)) }]
      : pane ? [{ label: "Rename", icon: "square-pen", act: () => run("pane.rename", { pane: target.pane }) }] : []),
    ...(term && APPS[pane?.app]
      ? [{ label: "Copy herdr context", icon: "layers", hint: "▸", act: () => openOverlay({ mod: "pane-menu", kind: "popup", width: 220,
          height: LEVELS.length * ROW + 10, props: { context: { terminal: term.address, pane: target.pane } } }) }]
      : []),
    split("right"),
    split("down"),
    { label: "Zoom", icon: "square", hint: shortcut("pane.zoom"), act: () => run("pane.zoom", { pane: target.pane }) },
    ...(term ? [sendItem(term.address)] : []),
    ...(term
      ? [toProgram
          ? { label: "Use Herdr right-click menu", icon: "terminal", act: () => run("terminal.right_click", { terminal: term.address, to: "menu" }) }
          : { label: "Send right-clicks to pane", icon: "terminal", act: () => run("terminal.right_click", { terminal: term.address, to: "program" }) }]
      : []),
    ...(parent ? [{ label: `Send back to ${parent.name || parent.address}`, icon: "terminal", act: () => run("terminal.park", { terminal: term.address }) }] : []),
    ...(git
      ? [...(term ? [{ ...worktreeItem({ menu: term.address, git: "repo", shell: !agents().some((a) => a.address === term.address) }), sep: true }] : []),
        ...(back ? [{ label: back.label, sep: !term, icon: "mods/back-to-master/back.svg", disabled: Boolean(back.hint), hint: back.hint,
          act: () => openOverlay({ mod: "back-to-master", kind: "dialog", modal: true, width: 440, height: 400,
            props: { space: space.id, folder, branch: probe.branch || probe.short } }) }] : [])]
      : []),
    ...(agent
      ? [{ label: "Quit", icon: "mods/space-tree/log-out.svg", sep: true, disabled: blocked, hint: blocked ? "needs you" : quitHint(pane.app),
          act: () => openEnd("quit", term.address) }]
      : []),
    { label: "Close pane", icon: "x", sep: !agent, hint: shortcut("pane.close"),
      act: () => (agent ? openEnd("pane", term.address, target.pane) : run("pane.close", { pane: target.pane })) },
  ];
}

// space-tree's quit or close dialog, which asks first when endPlan says so;
// a pane with nothing to ask about (or no agent left) closes at once. An
// agent already gone opens the dialog in its gone state. Returns at once:
// the dialog owns the job.
function openEnd(verb, address, pane) {
  const plan = endPlan({ verb, address, agents: agents(), terms: terminals() });
  if (verb === "pane" && !plan?.ask) return void run("pane.close", { pane });
  openOverlay({ mod: "space-tree", kind: "dialog", width: 420, height: endHeight(plan ?? { lines: [], kids: [], inner: [] }),
    props: { end: { verb, address, ...(pane ? { pane } : {}), start: Boolean(plan) && !plan.ask } } });
}

// The levels' popup: each hint counts the other agents its context lists.
function contextItems({ terminal, pane }) {
  const self = agents().find((a) => a.address === terminal);
  const offline = machines().filter((m) => m.layout === "unavailable").length;
  return LEVELS.map((l) => {
    const n = self ? others(l.key, self, agents(), spaces()).length : 0;
    const count = n ? `${n} agent${n === 1 ? "" : "s"}` : "none";
    return { label: l.label, icon: l.icon, hint: l.key === "everywhere" && offline ? `${count} · ${offline} offline` : count,
      act: () => addContext(terminal, pane, l.key) };
  });
}

// Puts the context on the clipboard and focuses the agent's pane, so the
// person pastes it and types the task after it.
async function addContext(terminal, pane, level) {
  const fail = (body) => notify({ title: "Couldn't copy herdr context", body, level: "error" });
  const self = agents().find((a) => a.address === terminal);
  if (!self) return fail(`${terminal} is gone`);
  const host = (await exec("uname", ["-n"])).stdout.trim();
  const labelsOf = (address) => terminals().find((k) => k.address === address)?.labels;
  const text = contextPrompt({ level, self, agents: agents(), spaces: spaces(), panes: panes(), labelsOf, names: (m) => m ?? host, now: new Date() });
  if (!(await copy(text))) return fail("the clipboard didn't take it");
  notify({ title: "Copied herdr context", body: "Paste it into the agent.", level: "success" });
  run("pane.focus", { pane });
}

// Send to space's popup: this computer's other spaces, each with its color,
// letter and pane count. A click leaves the move for space-tree's sidebar,
// which outlives this popup. `note`: what the move would close, if anything.
function sendItems({ terminal }) {
  const plan = sendPlan(terminal, { terms: terminals(), panes: panes(), spaces: spaces() });
  if (plan.reason) return [];
  return plan.targets.map((s) => ({
    label: s.name,
    avatar: s,
    hint: String(paneCount(s, panes())),
    act: () => setShared(JOB, { terminal, target: s.id }),
  }));
}

function sendNote({ terminal }) {
  const plan = sendPlan(terminal, { terms: terminals(), panes: panes(), spaces: spaces() });
  return plan.reason ? null : closingNote(plan.moving, panes(), spaces());
}

// Worktree's popup for the terminal at `terminal` (`shell`: it is no agent):
// `wt` is what the list found so far ({ state: "loading" }, { state:
// "failed", hint, sub }, or parseWorktrees' answer), `dirty` parseDirty's
// (null until known), `known` the agents its machine can start as last
// known, `asked()` resolves with them once knownAgents() has answered or
// given up, `q` what its field holds. Checkout rows, and the rows standing
// in for them, carry `row`: they go in the list that scrolls. A checkout's
// row starts the agent's kind there (a shell, for a shell) as a new tab in
// the terminal's space; New worktree… opens the dialog that makes one and
// opens it the same way, named from `q` when no branch is called that. Both
// use knownAgents' `run` for an agent's program, waiting for the answer when
// it isn't known yet, and APPS' command only when there is none: Codex run
// without its `run` flags shares a daemon that outlives the terminal.
function worktreeItems({ terminal, shell }, wt, dirty, known, asked, q) {
  const self = agents().find((a) => a.address === terminal);
  const status = (label, extra = {}) => ({ label, icon: "git-branch", disabled: true, row: true, ...extra });
  const pane = panes().find((p) => p.terminal === terminal);
  if (!shell && !self) return [status("That agent is gone")];
  if (!pane) return [status("That terminal is gone")];
  const space = self?.space ?? spaces().find((s) => (s.tabs ?? []).some((c) => c.id === pane.tab))?.id;
  const runOf = (list) => list.find((k) => k.key === self.program?.key)?.run;
  const command = async () => (self ? { argv: runOf(known) ?? runOf(await asked()) ?? [APPS[self.app]?.bin].filter(Boolean) } : {});
  const folder = paneCwd(pane, terminals().find((k) => k.address === terminal)?.labels);
  const listed = wt.git === "yes" && !wt.super
    ? worktreeRows(wt.list, occupants(wt.list, { agents: agents(), panes: panes(), terms: terminals(), self: terminal, on: machineOf(terminal) }), dirty)
    : [];
  const name = q.trim();
  const fresh = { label: name && !listed.some((r) => r.label === name) ? `New worktree “${name}”…` : "New worktree…", icon: "plus", hint: "new tab",
    sep: true, fresh: true,
    act: async () => openOverlay({ mod: "pane-menu", kind: "dialog", width: 440, height: 280,
      props: { create: { space, folder, on: machineOf(terminal), repo: wt.common ? repoName(wt.common) : null, branch: name, ...(await command()) } } }) };
  if (wt.state === "loading") return [status("Looking for worktrees…"), fresh];
  if (wt.state === "failed") return [status("Couldn't list worktrees", { hint: wt.hint, sub: wt.sub }), fresh];
  if (wt.git !== "yes") return [status("Not in a git repository")];
  if (wt.super) return [status(`Inside submodule ${wt.top.split("/").pop()}`, { hint: "not supported" })];
  const rows = listed.filter((r) => matches(r, q)).map((r) => ({ label: r.label, icon: "git-branch", hint: r.hint, sub: r.sub, mono: true,
    disabled: r.disabled, row: true, go: true, act: async () => run("tab.new", { space, folder: r.path, ...(await command()) }) }));
  const current = wt.list.find((w) => w.current);
  // The shipped worktree dialog, which closes the space as it removes the checkout.
  const remove = current && !current.main && space
    ? [{ label: "Remove this worktree…", icon: "x", act: () => openOverlay({ mod: "worktree", kind: "dialog", width: 440, height: 260, props: { space, action: "remove", folder } }) }]
    : [];
  return [...(rows.length ? rows : [status(`No worktree matches “${name}”`)]), fresh, ...remove];
}

// What Worktree's popup says under its items: what a click starts and where.
function worktreeNote({ terminal, shell }, wt) {
  const self = agents().find((a) => a.address === terminal);
  const pane = panes().find((p) => p.terminal === terminal);
  if ((!shell && !self) || !pane || wt.git !== "yes" || wt.super) return null;
  if (!wt.list.some((w) => !w.current && w.prunable == null)) return "No other worktrees yet.";
  const space = spaces().find((s) => s.id === self?.space || (s.tabs ?? []).some((c) => c.id === pane.tab))?.name ?? self?.space_name;
  if (!self) return `Opens a new shell tab in "${space}".`;
  const name = agentName(self, terminals().find((k) => k.address === terminal));
  return `Opens a new ${APPS[self.app]?.name ?? self.program?.name ?? "agent"} tab in "${space}". ${name} keeps running.`;
}

// The new pane is a shell in the split one's current folder. An agent is typed
// at its prompt rather than run as the pane's program, so it gets what the
// shell sets up there (direnv's dev shell) and leaves the shell when it exits.
function splitItems(split, agents) {
  const open = () => run("pane.split", { direction: split.direction, pane: split.pane });
  // terminals() lists the split's terminal a moment after pane.split returns.
  const start = (a) => async () => {
    const before = new Set(terminals().map((t) => t.address));
    open();
    let address;
    for (let i = 0; i < 50 && !address; i++) {
      address = terminals().find((t) => !before.has(t.address))?.address;
      if (!address) await exec("sleep", ["0.1"]);
    }
    if (address) await typeAtPrompt(address, a.run, a.name);
    else notify({ title: `Couldn't start ${a.name}`, body: "the split has no terminal", level: "error" });
  };
  return [
    { label: "Shell", icon: "terminal", act: open },
    ...agents.map((a, i) => ({ label: a.name, agent: a, sep: i === 0, act: start(a) })),
  ];
}

function splitHeight(terminal) {
  const n = (shared(KNOWN)?.[machineOf(terminal) ?? ""] ?? []).filter((a) => a.installed).length || 3;
  return (n + 1) * ROW + 19;
}

// The key bound to a command, for the hint on the right.
function shortcut(name) {
  return keys().find((b) => b.section === "global" && b.action === name)?.keys ?? "";
}

export default class PaneMenu extends View {
  init(_props, cx) {
    this.at = 0;
    this.handle = cx.focus_handle();
    this.handle.focus();
    const split = props()?.split;
    const target = props()?.target;
    const pane = target && panes().find((p) => p.pane === target.pane);
    if (pane?.terminal) {
      const folder = paneCwd(pane, terminals().find((k) => k.address === pane.terminal)?.labels);
      this.probe = null;
      cx.spawn(async (cx) => {
        try {
          const r = await sh(MENU_PROBE, folder, machineOf(pane.terminal));
          if (r.code === 0) this.probe = fields(r.stdout);
        } catch {}
        cx.notify();
      });
    }
    if (props()?.create) return this.initCreate(cx);
    const worktree = props()?.worktree;
    if (worktree) this.initWorktree(worktree, cx);
    if (!split && !worktree) return;
    const machine = split ? machineOf(panes().find((p) => p.pane === split.pane)?.terminal) : machineOf(worktree.terminal);
    const where = machine ?? "";
    this.agents = shared(KNOWN)?.[where] ?? [];
    this.asking = (async () => {
      try {
        this.agents = await knownAgents({ on: machine });
        setShared(KNOWN, { ...shared(KNOWN), [where]: this.agents });
      } catch {}
      this.asked = true;
    })();
    cx.spawn(async (cx) => {
      await this.asking;
      cx.notify();
    });
  }

  // The agents the machine can start, once knownAgents() has answered or
  // KNOWN_WAIT seconds have gone by: the last known ones when it failed or
  // is still asking.
  async knownNow() {
    if (!this.asked) await Promise.race([this.asking, exec("sleep", [String(KNOWN_WAIT)])]);
    return this.agents ?? [];
  }

  // Worktree's popup opens with nothing selected, so an Enter at once starts
  // nothing, and goes back to nothing when the list arrives: the items move
  // under the selection then. The list, then each checkout's changed files,
  // are asked for afresh on every open: a stale list would start agents in
  // the wrong place. Typing in the field filters the rows and drops the
  // selection too.
  initWorktree({ terminal }, cx) {
    this.at = -1;
    this.wt = { state: "loading" };
    this.dirty = null;
    this.q = "";
    this.input = InputState.new({ value: "", placeholder: "Filter, or name a new branch" });
    this.input.on("change", (_e, cx) => { this.q = this.input.value(); this.at = -1; cx.notify(); });
    this.input.focus();
    this.scroll = ScrollHandle.new();
    const pane = panes().find((p) => p.terminal === terminal);
    const folder = pane ? paneCwd(pane, terminals().find((k) => k.address === terminal)?.labels) : null;
    const on = machineOf(terminal);
    cx.spawn(async (cx) => {
      const began = Date.now();
      try {
        const r = await sh(WORKTREE_PROBE, folder, on, [], PROBE_MS);
        this.wt = r.code === 0 ? parseWorktrees(r.stdout) : { state: "failed", hint: "", sub: `git: ${lastLine(r.stderr || r.stdout)}` };
      } catch (err) {
        const away = machines().find((m) => m.name === on)?.layout === "unavailable";
        this.wt = { state: "failed", ...probeFailure(err, Date.now() - began, on, away) };
      }
      this.at = -1;
      cx.notify();
      const paths = (this.wt.list ?? []).filter((w) => w.prunable == null).map((w) => w.path);
      if (!paths.length || this.wt.super) return;
      try {
        const r = await sh(DIRTY_PROBE, folder, on, paths, DIRTY_MS);
        if (r.code === 0) this.dirty = parseDirty(r.stdout);
      } catch {}
      cx.notify();
    });
  }

  // New worktree's dialog: its field holds the branch, what the popup's field
  // held to start with. Enter makes the checkout, opens it as a tab in the
  // space and only then closes: closing ends the dialog's tasks.
  initCreate(cx) {
    this.branch = InputState.new({ value: props().create.branch ?? "", placeholder: "branch name" });
    this.branch.on("change", (_e, cx) => { this.error = ""; cx.notify(); });
    this.branch.on("submit", (_e, cx) => this.create(cx));
    this.branch.focus();
    this.error = "";
    this.busy = false;
    this.dir = null;
    cx.spawn(async (cx) => {
      try {
        this.dir = worktreesDir(await readTextFile(`${appHome()}/settings.json`));
      } catch (err) {
        this.error = String(err?.message ?? err);
      }
      cx.notify();
    });
  }

  create(cx) {
    const c = props().create;
    const branch = this.branch.value().trim();
    if (this.busy || !this.dir) return;
    if (!branch) {
      this.error = "Type a branch name.";
      return cx.notify();
    }
    this.busy = true;
    this.error = "";
    cx.notify();
    cx.spawn(async (cx) => {
      try {
        const r = await sh(CREATE, c.folder, c.on, [this.dir, branch, slug(branch)], CREATE_MS);
        if (r.code === 0) {
          run("tab.new", { space: c.space, folder: r.stdout.trim().split("\n").at(-1), ...(c.argv ? { argv: c.argv } : {}) });
          return closeOverlay(props()?.overlay);
        }
        this.error = lastLine(r.stderr || r.stdout) || "git worktree add failed.";
      } catch (err) {
        this.error = String(err?.message ?? err);
      }
      this.busy = false;
      cx.notify();
    });
  }

  items() {
    const p = props() ?? {};
    if (p.context) return contextItems(p.context);
    if (p.worktree) return worktreeItems(p.worktree, this.wt, this.dirty, this.agents ?? [], () => this.knownNow(), this.q);
    if (p.send) return sendItems(p.send);
    return p.split ? splitItems(p.split, (this.agents ?? []).filter((a) => a.installed)) : paneItems(p.target ?? {}, this.probe);
  }

  // An act that returns a promise keeps the menu open until it settles:
  // closing the overlay cancels the mod's unfinished work.
  async choose(i) {
    const it = this.items()[i];
    if (!it || it.disabled || this.busy) return;
    this.busy = true;
    try {
      await it.act();
    } finally {
      closeOverlay(props()?.overlay);
    }
  }

  icon(t, it) {
    return it.avatar
      ? h_flex().size(16).flex_none().rounded(4).bg(spaceColor(it.avatar.id, t)).items_center().justify_center()
        .text_size(9.5).font_bold().text_color("#ffffff").child([...it.avatar.name][0]?.toUpperCase() ?? "?")
      : it.agent
      ? (it.agent.tint ? svg(it.agent.icon).size(14).flex_none().text_color(t.muted) : image(it.agent.icon).size(14).flex_none())
      : svg(it.icon.includes("/") ? it.icon : `mods/workspace-chrome/${it.icon}.svg`).size(14).flex_none().text_color(it.disabled ? t.dim : t.muted);
  }

  // Item `it`, the `i`th, with the line above it that `sep` asks for.
  item(t, it, i, mono) {
    return v_flex()
      .when(Boolean(it.sep) && i > 0, (el) => el.child(div().mx(7).my(4).h(1).bg(t.border)))
      .child(h_flex().id(`pm-${i}`).h(it.sub ? SUB_ROW : ROW).px(8).gap(9).rounded(7).items_center()
        .text_color(it.disabled ? t.dim : t.foreground)
        .when(i === this.at && !it.disabled, (el) => el.bg(t.selected))
        .when(!it.disabled, (el) => el.hover((s) => s.bg(t.hover)).on_click(() => this.choose(i)))
        .child(this.icon(t, it))
        .child(it.sub
          ? v_flex().flex_1().min_w(0)
            .child(div().truncate().when(Boolean(it.mono), (el) => el.font_family(mono).text_size(12).when(!it.disabled, (l) => l.text_color(t.accent))).child(it.label))
            .child(div().truncate().font_family(mono).text_size(11).text_color(t.dim).child(it.sub))
          : div().flex_1().truncate().child(it.label))
        .child(div().text_size(11).text_color(t.dim).child(it.hint ?? "")));
  }

  note(t, note) {
    return div().mt(4).pt(7).pb(3).px(8).border_t(1).border_color(t.border).text_size(11.5).line_height("17px").text_color(t.muted).child(note);
  }

  render(cx) {
    const t = theme();
    const p = props() ?? {};
    if (p.create) return this.renderCreate(t, p.create);
    const list = this.items();
    if (p.worktree) return this.renderWorktree(t, list, worktreeNote(p.worktree, this.wt));
    const note = p.send ? sendNote(p.send) : null;
    return v_flex()
      .id("pane-menu")
      .track_focus(this.handle)
      .w_full()
      .min_h(0)
      .p(5)
      .bg(t.popover)
      .text_size(12.8)
      .on_key_down((e, cx) => {
        if (e.key === "down") this.at = (this.at + 1) % list.length;
        else if (e.key === "up") this.at = (this.at <= 0 ? list.length : this.at) - 1;
        else if (e.key === "enter" || (e.key === "right" && list[this.at]?.hint === "▸")) this.choose(this.at);
        else if (e.key === "escape") closeOverlay(p.overlay);
        else return;
        cx.notify();
      })
      .children(list.map((it, i) => this.item(t, it, i, null)))
      .when(Boolean(note), (el) => el.child(this.note(t, note)));
  }

  // Worktree's popup: the field, the rows in a list that scrolls past
  // LIST_ROWS, the items under it, the note. Keys reach here from the field:
  // ↑ and ↓ move the selection, Enter starts it, or with none and nothing
  // matching what was typed, opens New worktree with that name.
  renderWorktree(t, list, note) {
    const mono = settings().font_family ?? "JetBrains Mono";
    const rows = list.filter((it) => it.row);
    const total = this.wt.git === "yes" && !this.wt.super ? this.wt.list.length : 0;
    const count = !total ? "" : this.q.trim() ? `${rows.filter((it) => it.go).length} of ${total}` : `${total} worktree${total === 1 ? "" : "s"}`;
    return v_flex()
      .id("pane-menu")
      .track_focus(this.handle)
      .w_full()
      .min_h(0)
      .p(5)
      .bg(t.popover)
      .text_size(12.8)
      .on_key_down((e, cx) => {
        if (e.key === "down" || e.key === "up") {
          this.at = e.key === "down" ? (this.at + 1) % list.length : (this.at <= 0 ? list.length : this.at) - 1;
          if (list[this.at]?.row) this.scroll.scroll_to_item(this.at);
          cx.stop_propagation();
        } else if (e.key === "enter") {
          const pick = this.at >= 0 ? this.at : this.q.trim() && !list.some((it) => it.go) ? list.findIndex((it) => it.fresh) : -1;
          if (pick >= 0) this.choose(pick);
        } else if (e.key === "escape") closeOverlay(props().overlay);
        else return;
        cx.notify();
      })
      .child(h_flex().h(32).mb(6).px(10).gap(8).items_center().rounded(6).border(1).border_color(t.accent).bg(t.background)
        .child(svg("mods/workspace-chrome/search.svg").size(14).flex_none().text_color(t.dim))
        .child(Input.new(this.input).flex_1().min_w(0).font_family(mono).text_size(12.5).text_color(t.foreground))
        .child(div().flex_none().text_size(11).text_color(t.dim).child(count)))
      .child(v_flex().id("wt-list").max_h(LIST_H).overflow_y_scrollbar().track_scroll(this.scroll)
        .children(rows.map((it, i) => this.item(t, it, i, mono))))
      .children(list.slice(rows.length).map((it, j) => this.item(t, it, rows.length + j, mono)))
      .when(Boolean(note), (el) => el.child(this.note(t, note)));
  }

  // New worktree's dialog: where the checkout goes, the branch, and Cancel
  // and Create. Both are off while it works: closing then would leave the
  // checkout made but not opened.
  renderCreate(t, c) {
    const mono = settings().font_family ?? "JetBrains Mono";
    const space = spaces().find((s) => s.id === c.space)?.name ?? c.space;
    const where = this.dir ? `${this.dir}/${c.repo ? `${c.repo}/` : ""}` : "…";
    const button = (id, text, primary, off, act) => h_flex().id(id).h(32).px(14).items_center().rounded(8)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(off ? t.dim : primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium()
      .when(!off, (el) => el.cursor_pointer().hover((s) => s.opacity(0.88)).on_click(act))
      .child(text);
    return v_flex()
      .id("pane-menu")
      .track_focus(this.handle)
      .size_full()
      .p(18)
      .gap(12)
      .bg(t.popover)
      .text_size(13)
      .child(div().text_size(15).font_semibold().text_color(t.foreground).child(c.repo ? `New worktree of ${c.repo}` : "New worktree"))
      .child(div().line_height("19px").text_color(t.muted)
        .child(`Opens as a new tab in “${space}”, on a checkout in ${where}. A branch that exists is checked out; a new one starts from here.`))
      .child(Input.new(this.branch).h(32).px(10).items_center().rounded(6).border(1).border_color(this.error ? t.blocked : t.accent).bg(t.background)
        .font_family(mono).text_size(12.5).text_color(t.foreground))
      .when(Boolean(this.error), (el) => el.child(div().text_color(t.blocked).child(this.error)))
      .child(div().flex_1())
      .child(h_flex().gap(8).items_center()
        .when(this.busy, (el) => el.child(h_flex().gap(6).text_size(11).text_color(t.dim)
          .child(div().frames(["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"], 90)).child("working…")))
        .child(div().flex_1())
        .child(button("create-cancel", "Cancel", false, this.busy, () => closeOverlay(props()?.overlay)))
        .child(button("create-go", "Create", true, this.busy || !this.dir, (_e, cx) => this.create(cx))));
  }
}
