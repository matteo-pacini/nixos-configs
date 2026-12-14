// The terminal right-click menu of the workbench layout (its `terminal_menu`):
// the shipped `menu` mod's pane items, plus Rename (an agent's through
// lib/name.js, any other pane's with pane.rename); where the pane works in a
// git checkout, New, Open and Remove worktree and Back to the default branch
// (the back-to-master dialog), acting on that checkout; for a
// Claude Code, Codex or opencode, Copy herdr context, whose second menu picks
// how much of herdr to tell it about (lib/context.js); Send to space, whose
// second menu picks one of this computer's other spaces (lib/send.js); Quit, with Close
// pane asking first in space-tree's dialog as Quit does; and splits that open a
// second menu choosing what runs in the new pane: a shell (the default, first
// and selected) or an agent installed on the pane's machine.
// Props from the app: { tab: "pane", target: { pane, terminal }, overlay }; the
// second menus get { context: { terminal, pane } }, { split: { direction, pane } }
// or { send: { terminal } } (also opened from space-tree's agent menu).

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { run, props, closeOverlay, openOverlay, theme, keys, terminals, panes, knownAgents, shared, setShared, notify, exec, agents, spaces, machines } from "herdr";
import { JOB, sendPlan, sendItem, closingNote, paneCount } from "./lib/send.js";
import { spaceColor } from "./lib/ui.js";
import { MENU_PROBE, sh, fields, backItem } from "./lib/back.js";
import { paneCwd } from "./lib/place.js";
import { APPS, typeAtPrompt } from "./lib/agents.js";
import { LEVELS, contextPrompt, copy, others } from "./lib/context.js";
import { isClaude, renameValue, openRename } from "./lib/name.js";
import { endPlan, endHeight, quitHint } from "./lib/end.js";

// The agents each machine last reported, so the split menu fills at once
// while knownAgents() checks again.
const KNOWN = "pane-menu.agents";
const ROW = 31;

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
  const worktree = (label, action, size) => ({ label, icon: "git-branch",
    act: () => openOverlay({ mod: "worktree", kind: "dialog", ...size, props: { space: space.id, action, folder } }) });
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
      ? [{ ...worktree("New worktree", "new", { width: 440, height: 260 }), sep: true },
        worktree("Open worktree", "open", { width: 560, height: 480 }),
        ...(probe.linked === "1" ? [worktree("Remove worktree", "remove", { width: 440, height: 260 })] : []),
        ...(back ? [{ label: back.label, icon: "mods/back-to-master/back.svg", disabled: Boolean(back.hint), hint: back.hint,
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
    if (!split) return;
    const machine = machineOf(panes().find((p) => p.pane === split.pane)?.terminal);
    const where = machine ?? "";
    this.agents = shared(KNOWN)?.[where] ?? [];
    cx.spawn(async (cx) => {
      try {
        this.agents = await knownAgents({ on: machine });
        setShared(KNOWN, { ...shared(KNOWN), [where]: this.agents });
      } catch {}
      cx.notify();
    });
  }

  items() {
    const p = props() ?? {};
    if (p.context) return contextItems(p.context);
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

  render(cx) {
    const t = theme();
    const list = this.items();
    const note = props()?.send ? sendNote(props().send) : null;
    const icon = (it) => it.avatar
      ? h_flex().size(16).flex_none().rounded(4).bg(spaceColor(it.avatar.id, t)).items_center().justify_center()
        .text_size(9.5).font_bold().text_color("#ffffff").child([...it.avatar.name][0]?.toUpperCase() ?? "?")
      : it.agent
      ? (it.agent.tint ? svg(it.agent.icon).size(14).flex_none().text_color(t.muted) : image(it.agent.icon).size(14).flex_none())
      : svg(it.icon.includes("/") ? it.icon : `mods/workspace-chrome/${it.icon}.svg`).size(14).flex_none().text_color(it.disabled ? t.dim : t.muted);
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
        else if (e.key === "up") this.at = (this.at + list.length - 1) % list.length;
        else if (e.key === "enter" || (e.key === "right" && list[this.at]?.hint === "▸")) this.choose(this.at);
        else if (e.key === "escape") closeOverlay(props().overlay);
        else return;
        cx.notify();
      })
      .children(list.map((it, i) => v_flex()
        .when(Boolean(it.sep) && i > 0, (el) => el.child(div().mx(7).my(4).h(1).bg(t.border)))
        .child(h_flex().id(`pm-${i}`).h(ROW).px(8).gap(9).rounded(7).items_center()
          .text_color(it.disabled ? t.dim : t.foreground)
          .when(i === this.at && !it.disabled, (el) => el.bg(t.selected))
          .when(!it.disabled, (el) => el.hover((s) => s.bg(t.hover)).on_click(() => this.choose(i)))
          .child(icon(it))
          .child(div().flex_1().truncate().child(it.label))
          .child(div().text_size(11).text_color(t.dim).child(it.hint ?? "")))))
      .when(Boolean(note), (el) => el.child(div().mt(4).pt(7).pb(3).px(8).border_t(1).border_color(t.border)
        .text_size(11.5).line_height("17px").text_color(t.muted).child(note)));
  }
}
