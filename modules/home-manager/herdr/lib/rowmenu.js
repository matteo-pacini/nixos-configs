// The right-click menus of a terminal's row in the tree, and of its card in
// Show all. space-tree draws them, by props: an agent's ({ menu }), a shell's
// ({ menu, shell }) and a sub-agent's ({ menu, sub }).

import { hc, keys, notify, openOverlay, run } from "herdr";
import { APPS } from "./agents.js";
import { closeTerminal, openEnd, quitHint } from "./end.js";
import { later } from "./later.js";
import { isClaude, openRename, renameValue } from "./name.js";
import { sendItem } from "./send.js";
import { show } from "./stage.js";
import { worktreeItem } from "./worktrees.js";

// Types `text` and Enter into an agent's terminal (`machine/t7` for a remote one).
async function sendTo(address, text) {
  const r = await hc(["send", address, text]);
  if (r.code !== 0) notify({ title: `Couldn't send ${text}`, body: r.stderr || r.stdout, level: "error" });
}

const keyOf = (action) => keys().find((b) => b.section === "global" && b.action === action)?.keys ?? "";

// A shell's menu: it has no state and no session, and no floating shell.
const shellItems = (p) => [
  { label: "Rename", icon: "square-pen", act: () => run("pane.rename", { pane: p.pane }) },
  sendItem(p.menu),
  ...(p.git !== "none" ? [worktreeItem(p)] : []),
  { label: "Close", icon: "x", sep: true, act: () => closeTerminal(p.menu) },
];

// The agent menu's items; `p` is the popup's props. The slash commands are
// Claude-only, and off while the agent waits on a prompt: the Enter after the
// command would answer that prompt instead.
function agentItems(p) {
  const slash = (label, icon, command) =>
    ({ label, icon, disabled: p.blocked, hint: p.blocked ? "needs you" : command, act: () => sendTo(p.menu, command) });
  return [
    { label: "Floating shell", icon: "mods/float-bar/float.svg", hint: keyOf("status-bar.float"), act: () => { show(p.menu); later("openFloat", p.menu); } },
    { label: "Rename", icon: "square-pen", sep: true, act: () => openRename(p.menu, p.value ?? "", p.claude) },
    ...(p.claude ? [slash("Clear", "terminal", "/clear"), slash("Compact", "layers", "/compact")] : []),
    ...(p.restart ? [{ label: `Restart on ${p.restart.latest}`, icon: "terminal", disabled: p.busy, hint: p.busy ? "wait for idle" : "resume",
      act: () => later("restartAgent", p.menu, p.restart.app, p.restart.session) }] : []),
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

/** The items of the menu with props `p`: { label, icon, hint?, disabled?,
 *  sep?, ends?, act }. */
export const menuItems = (p) => (p.sub ? endItems(p, false) : p.shell ? shellItems(p) : agentItems(p));
// A popup is as tall as its items, and the lines between them.
const menuHeight = (list) => list.length * 31 + 10 + 9 * list.filter((it, i) => it.sep && i > 0).length;

const open = (p, width) => openOverlay({ mod: "space-tree", kind: "popup", width, height: menuHeight(menuItems(p)), props: p });

/** Opens agent `a`'s menu (an agents() entry; `k` its terminals() entry).
 *  `git`: what is known of its folder, "repo", "none" or "unknown".
 *  `restart`: { app, latest, session } when a newer version can take over. */
export const openAgentMenu = (a, k, git, restart = null) => open({ menu: a.address, value: renameValue(a, k), claude: isClaude(a), blocked: a.status === "blocked",
  restart, busy: a.status === "blocked" || a.status === "working", app: a.app, git }, 220);

/** Opens the menu of the shell in pane `p` (a panes() entry). */
export const openShellMenu = (p, git) => open({ menu: p.terminal, shell: true, pane: p.pane, git }, 220);

/** Opens the menu of the sub-agent `k` (a terminals() entry). */
export const openSubMenu = (k, blocked) => open({ menu: k.address, sub: true, app: k.report?.app, blocked }, 200);
