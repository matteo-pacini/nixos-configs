// What an agent is called, and renaming it. space-tree's agent rows, pane-header and
// the Rename dialog (space-tree's, opened from its agent menu and from pane-menu)
// share this, so the sidebar and the pane header always show the same name.
//
// The name is the terminal's `agent.name` label, else its title. Not for
// Claude Code, whose title is one it makes up until the session is named:
// there the name is the one a person gave the session (`claude.name`, from
// scripts/claude-statusline.sh), else the folder it works in, else
// "Claude Code". Its made-up title (`claude.auto_title`) is never the name;
// space-tree's tooltip shows it beside the name. A Claude Code session
// takes a rename made here as its name at its next message
// (scripts/claude-title.sh), which removes the label, so for Claude Code the
// label only lasts until then.

import { openOverlay } from "herdr";
import { DIR } from "./place.js";

/** The person's name for an agent. */
export const NAME = "agent.name";
// The terminal's title when NAME was set: scripts/claude-title.sh tells from it
// whether Claude Code was renamed after.
const BASE = "agent.name_base";
// The Claude Code session NAME was set for: scripts/claude-title.sh gives the
// name to no other.
const FOR = "agent.name_session";
// A Claude Code session's name, set only when a person gave it.
const SESSION_NAME = "claude.name";
/** The title Claude Code made up for a session nobody named; absent once
 *  it is named. */
export const AUTO_TITLE = "claude.auto_title";
const SESSION = "claude.session";

/** A terminal title without the status glyph a program puts in front of it. */
export const clean = (s) => (s ?? "").replace(/^[^\p{L}\p{N}]+/u, "").trim();

/** Whether `a` (an agents() or panes() entry) is a Claude Code agent. */
export const isClaude = (a) => a?.app === "claude-code";

/** The last part of a path; "" for none. */
const base = (path) => (path ?? "").replace(/\/+$/, "").split("/").pop();

/** The name of agent `a` (an agents() or panes() entry); `term` is its
 *  terminals() entry, if listed yet. A Claude Code session nobody named is
 *  called after the folder it works in: its status line's `agent.dir`, else
 *  `a.cwd`, else `term.cwd`. */
export function agentName(a, term) {
  const own = term?.labels?.[NAME] || term?.name;
  if (isClaude(a)) {
    return own || term?.labels?.[SESSION_NAME]
      || base(term?.labels?.[DIR] || a.cwd || term?.cwd) || "Claude Code";
  }
  return own || clean(a.title) || a.program?.name || a.address;
}

/** What pane-header and space-tree call pane `p` (a panes() entry): an
 *  agent's name as agentName gives it; else the name somebody gave the pane
 *  (pane.rename), else a shell's program, else the terminal's title. */
export function paneName(p, term) {
  if (p.app || p.program?.agent) return agentName({ ...p, address: p.terminal }, term);
  return p.name || (p.program?.shell && p.program.name) || p.title || p.program?.name || "shell";
}

/** What a terminal without a pane (`k`, a terminals() entry: a sub-agent, a
 *  command an agent ran) is called. */
export const kidName = (k) => k.labels?.[NAME] || k.name || k.template || k.program?.name || k.address;

/** The name of the terminal at `address` wherever it is shown, or null when
 *  it is gone. `panes` is panes(), `terms` is terminals(). */
export function terminalName(address, panes, terms) {
  const k = terms.find((x) => x.address === address), p = panes.find((x) => x.terminal === address);
  return p ? paneName(p, k) : k ? kidName(k) : null;
}

/** The name the Rename dialog starts from for `a` (an agents() or panes()
 *  entry): the label, or for Claude Code the name a person gave the
 *  session, since saving renames the session. Never the folder or a made-up
 *  title. */
export function renameValue(a, term) {
  return term?.labels?.[NAME] || (isClaude(a) && term?.labels?.[SESSION_NAME]) || "";
}

/** The `hc label` arguments that rename `a` to `value`; `term` is its
 *  terminals() entry. Empty removes the name. */
export function renameLabels(value, a, term) {
  const name = value.trim();
  const claude = name && isClaude(a);
  return [`${NAME}=${name}`, `${BASE}=${claude ? clean(a.title) : ""}`,
    `${FOR}=${(claude && term?.labels?.[SESSION]) || ""}`];
}

/** Opens space-tree's Rename dialog for the agent at `address`, starting from
 *  `value`; `claude`: it is a Claude Code agent. */
export function openRename(address, value, claude) {
  // The Claude Code hint is two lines.
  openOverlay({ mod: "space-tree", kind: "dialog", width: 380, height: claude ? 236 : 220,
    props: { rename: address, value, claude } });
}
