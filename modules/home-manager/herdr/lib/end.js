// What ending an agent will do, for the dialog that asks first (Quit and
// Close, drawn by space-tree). lib/agents.js does the ending.

import { agents, openOverlay, panes, run, terminals } from "herdr";
import { APPS } from "./agents.js";
import { floatOf, floatRuns } from "./float.js";
import { agentName } from "./name.js";
import { KEEP } from "./warm.js";

// Claude Code's own sub-agents still going, as the herdr Claude Code mod
// writes them (claude-mods/subagents/hooks/label.js).
const SUBAGENTS = "agent.subagents";

/** Claude Code's own sub-agents in terminal `labels`:
 *  [{ description, type, status }], [] when there are none or the label
 *  isn't a JSON array. */
export function parseSubagents(labels) {
  try {
    const list = JSON.parse(labels?.[SUBAGENTS] || "[]");
    return Array.isArray(list) ? list.filter((s) => s && typeof s === "object").map(({ description, type, status }) => ({ description, type, status })) : [];
  } catch {
    return [];
  }
}

/** How agent `app` (an APPS key or entry) is quit by hand, for a menu hint:
 *  "/exit", "/quit", "ctrl+c"; "" for anything else. */
export function quitHint(app) {
  const quit = (typeof app === "string" ? APPS[app] : app)?.quit ?? "";
  return quit.startsWith("keys:") ? quit.slice(5) : quit;
}

/** A sub-agent's state as the tree, pane-header and the end dialog show it:
 *  its agents() status (`listed`: address -> status), else its terminal's
 *  (`k`, a terminals() entry). Error reads as "blocked", and done as "idle":
 *  it reports to its parent, and the parent's done is the news. */
export const kidStatus = (k, listed) => {
  const s = listed.get(k.address) ?? k.status;
  return s === "error" ? "blocked" : s === "done" ? "idle" : s;
};

/** What ending the agent at `address` does. `verb` is "quit" or
 *  "close"; `agents` is agents(), `terms` is terminals(). Null when its
 *  terminal is gone or has ended. Otherwise
 *  { ask, title, primary, app, addr, machine, name, lines, kids, inner }:
 *  - ask: whether to ask first (it is working or needs you, has sub-agents of
 *    either kind, is kept warm, or its floating shell runs something);
 *  - app: the agent's name for people ("Claude Code"), else its program's;
 *  - machine: "nexus" for "nexus/t4k", else "this computer";
 *  - lines: [{ text, tone, cmd? }], tone "caution", "blocked" or "muted";
 *    cmd, when present, is a command to show whole under the text and copy
 *    ("claude --resume <id>");
 *  - kids: the live terminals under it, depth first:
 *    [{ address, name, status, depth, warm }];
 *  - inner: parseSubagents() of its terminal. */
export function endPlan({ verb, address, agents, terms }) {
  const me = terms.find((k) => k.address === address);
  if (me?.state !== "live") return null;
  const listed = new Map(agents.map((a) => [a.address, a.status]));
  const a = agents.find((x) => x.address === address);
  const appKey = a?.app ?? me.report?.app;
  const known = APPS[appKey];
  const name = agentName(a ?? { address, app: appKey, title: me.title }, me);
  const status = a?.status ?? kidStatus(me, listed);
  const kids = [];
  const walk = (at, depth) => {
    for (const k of terms.filter((t) => t.parent === at && t.state === "live")) {
      kids.push({ address: k.address, name: agentName(agents.find((x) => x.address === k.address) ?? { address: k.address, app: k.report?.app, title: k.title }, k),
        status: kidStatus(k, listed), depth, warm: Boolean(k.labels?.[KEEP]) });
      walk(k.address, depth + 1);
    }
  };
  walk(address, 0);
  const inner = parseSubagents(me.labels);
  const working = status === "working", blocked = status === "blocked";
  const warm = Boolean(me.labels?.[KEEP]);
  const session = known && me.labels?.[known.session];
  const cmd = session ? `${known.resume} ${session}` : "";

  const lines = [];
  const say = (text, tone, cmd) => lines.push(cmd ? { text, tone, cmd } : { text, tone });
  if (working) {
    if (verb === "close") say("It is working. Closing stops it mid-turn.", "caution");
    else say(appKey === "codex" ? "It is working. Quitting stops its turn." : "It is working. Quitting stops its turn first.", "caution");
  }
  if (blocked) {
    say(`It needs you: ${me.labels?.["agent.ask"] ?? ""}`.trim(), "blocked");
    if (verb !== "quit") say("Closing ends it without an answer.", "muted");
  }
  if (warm) {
    if (verb !== "quit") say("Its cache is no longer kept warm.", "muted");
    else say(kids.some((k) => k.warm) ? "Keep cache warm goes off, here and on its sub-agents." : "Keep cache warm goes off.", "muted");
  }
  const runs = floatRuns(floatOf(address, terms));
  if (runs) say(`Its floating shell ends too: ${runs}.`, "caution");
  if (verb === "quit" && a?.pane) say("Its terminal stays, at the shell.", "muted");
  else say(a?.pane && cmd ? "Its terminal ends. This still opens the session:" : "Its terminal ends.", "muted", a?.pane ? cmd : "");

  const machine = address.includes("/") ? address.split("/")[0] : "this computer";
  const [title, primary] = verb === "quit" ? [`Quit ${name}?`, "Quit"] : [`Close ${name}?`, "Close"];
  return {
    ask: working || blocked || kids.length > 0 || inner.length > 0 || warm || Boolean(runs),
    title, primary, app: known?.name ?? a?.program?.name ?? (me.argv?.[0] ?? "").split("/").pop(),
    addr: address, machine, name, lines, kids, inner,
  };
}

/** The end dialog's height in px for `plan` (what endPlan returns): room for
 *  its confirm state and for the two-line failure states it can turn into. */
export function endHeight(plan) {
  // A box of sub-agents: gap, head 16 + gap 4 + padding 8 + border 2, 24 a row.
  const box = (n) => (n ? 14 + 30 + 24 * n : 0);
  // A line: gap, 19 a row, wrapping at about 56 characters. It wraps between
  // words, so a long word (a path in what it asks) moves whole to the next
  // row and leaves the rest of its row empty.
  const rows = (text) => {
    let n = 1, at = 0;
    for (const w of text.split(" ")) {
      if (at && at + 1 + w.length <= 56) at += 1 + w.length;
      else {
        if (at) n++;
        n += Math.max(0, Math.ceil(w.length / 56) - 1);
        at = w.length % 56 || Math.min(w.length, 56);
      }
    }
    return n;
  };
  // A command under its line: gap 6, then its box: a 16 px row of 10.5
  // type, padding 14 and border 2.
  const cmd = (l) => (l.cmd ? 6 + 32 : 0);
  const text = (lines) => lines.reduce((h, l) => h + 14 + 19 * rows(l.text) + cmd(l), 0);
  const body = text(plan.lines) + box(plan.kids.length) + box(plan.inner.length);
  // Padding, title and its sub line, the body or two 2-row lines, a spacer, the buttons.
  return 36 + 42 + Math.max(body, 2 * (14 + 38)) + 14 + 14 + 32;
}

/** Quits or closes (`verb`) the agent at `address` in space-tree's dialog,
 *  which asks first when endPlan says so and otherwise runs at once. Returns
 *  at once: the dialog owns the job. */
export function openEnd(verb, address) {
  const plan = endPlan({ verb, address, agents: agents(), terms: terminals() });
  openOverlay({ mod: "space-tree", kind: "dialog", width: 420, height: endHeight(plan ?? { lines: [], kids: [], inner: [] }),
    props: { end: { verb, address, start: Boolean(plan) && !plan.ask } } });
}

/** Closes the terminal at `address`: through openEnd for an agent, a
 *  sub-agent or anything with terminals under it, at once for a shell. */
export function closeTerminal(address) {
  const k = terminals().find((x) => x.address === address), pane = panes().find((p) => p.terminal === address);
  if (!pane || pane.app || k?.parent || terminals().some((x) => x.parent === address && x.state === "live")) openEnd("close", address);
  else run("pane.close", { pane: pane.pane });
}
