// Keep cache warm: a switch on a Claude Code terminal. While it's on, the
// herdr-keep-warm mod inside that Claude Code session (claude-mods/keep-warm)
// refreshes the agent's prompt cache every 25 idle minutes. The switch covers
// a branch of the agent tree: flipping it flips the live Claude Code
// sub-agents under it too (terminals' `parent`).
// pane-header and space-tree's peek draw the switch, and space-tree marks the
// agents that have it on.
// Everything goes through terminal labels: the person's switch (KEEP), the
// cache's expiry and lifetime from scripts/claude-statusline.sh, and what the
// mod reports back.

import { hc, notify, terminals } from "herdr";

/** The switch: any value is on. */
export const KEEP = "agent.keep_warm";
const TTL = "agent.cache_ttl";
const STATE = "agent.warm_state";
const FAILED = "agent.warm_failed";
// Matches PING_EVERY_MS in claude-mods/keep-warm/hooks/logic.js.
const PING_EVERY_MIN = 25;

const SHORT_TIP = "This session's cache lasts 5 minutes.";

// What the agent reports of itself (OSC 7501), as terminals() carries it.
const isClaude = (k) => k.report?.app === "claude-code";
// What turning a branch on labels: a 5-minute cache can't be kept, and one not
// reported yet (before the first answer) may still be an hour.
const keepable = (k) => isClaude(k) && k.labels?.[TTL] !== "5m";

/** The live terminals under `address` in `terms` (terminals() entries), at
 *  any depth, through terminals of every kind: a shell or Codex between two
 *  Claude Codes doesn't cut the branch. */
export function descendants(terms, address) {
  const found = [];
  const seen = new Set([address]);
  for (let i = -1; i < found.length; i++) {
    const at = i < 0 ? address : found[i].address;
    for (const k of terms) {
      if (k.parent === at && k.state === "live" && !seen.has(k.address)) {
        seen.add(k.address);
        found.push(k);
      }
    }
  }
  return found;
}

/** The Claude Code sub-agents under `address`: `warm`, how many have the
 *  switch on; `keepable`, how many turning it on would cover. */
export function branch(terms, address) {
  const under = descendants(terms, address);
  return { warm: under.filter((k) => isClaude(k) && k.labels?.[KEEP]).length, keepable: under.filter(keepable).length };
}

const its = (n) => (n === 1 ? "its sub-agent" : `its ${n} sub-agents`);
const theyStay = (n) => (n === 1 ? "Its sub-agent stays warm." : `Its ${n} sub-agents stay warm.`);

/** What the switch shows for a Claude Code terminal with `labels` whose agent
 *  is in `status`, at `now` (ms), with `subs` its branch() (none by default):
 *  { on, kind, text, tip }, or null for no switch (it's off, and the terminal
 *  reports no cache to keep). On, the text ends "· +N" for N warm
 *  sub-agents, and the tips say a click stops them all.
 *  `kind`:
 *  - `off`: can be turned on;
 *  - `short`: off, and can't be turned on: its cache lasts 5 minutes;
 *  - `warm`: on, counting down to the next refresh;
 *  - `refreshing`: on, a refresh is running;
 *  - `working`: on, the agent's own requests keep the cache;
 *  - `paused`: on, but no refresh can run;
 *  - `cold`: on, and the cache has expired. */
export function warmth(labels, status, now, subs = { warm: 0, keepable: 0 }) {
  const on = Boolean(labels?.[KEEP]);
  const ttl = labels?.[TTL];
  if (!on && !ttl) return null;
  const short = ttl === "5m";
  if (!on) {
    const tip = short ? SHORT_TIP : subs.keepable ? `Keeps this agent and ${its(subs.keepable)} warm.` : "";
    return { on, kind: short ? "short" : "off", text: "Keep cache warm", tip };
  }
  const until = parseInt(labels["agent.cache_until"], 10) * 1000;
  const minutes = Math.floor((until - now) / 60000);
  const left = Number.isNaN(until) ? "" : ` · ${minutes < 1 ? "<1" : minutes}m`;
  const n = subs.warm;
  const more = n ? ` · +${n}` : "";
  const all = n ? `${theyStay(n)} Click to stop all.` : "";
  const stop = n ? `Refreshed every ${PING_EVERY_MIN} idle minutes, with ${its(n)}. Click to stop all.` : `Refreshed every ${PING_EVERY_MIN} idle minutes. Click to stop.`;
  const say = (kind, text, tip) => ({ on, kind, text: text + more, tip });
  if (status === "working") return say("working", "Warm", stop);
  if (labels[STATE] === "refreshing") return say("refreshing", "Refreshing", stop);
  // The mod stopped: a refresh found the cache gone, whatever expiry Claude
  // Code still counts down to.
  if (until <= now || labels[FAILED]) return say("cold", "Cache cold", n ? `Resumes at the agent's next turn. ${all}` : "Resumes at the agent's next turn. Click to stop.");
  if (status === "blocked") return say("paused", `Warm paused${left}`, n ? `Paused while it needs you. ${all}` : "Paused while it needs you.");
  if (short) return say("paused", `Warm paused${left}`, n ? `${SHORT_TIP} ${all}` : SHORT_TIP);
  return say("warm", `Warm${left}`, stop);
}

// hc's exit codes for a terminal that is gone or has ended: a sub-agent that
// went away mid-cascade has nothing left to change.
const GONE = new Set([3, 11]);

/** Turns the switch on the terminal at `address` (`machine/t7` when remote)
 *  on or off, and on its branch: on labels the live Claude Code sub-agents
 *  under it that can be kept (not a 5-minute cache), off clears every one
 *  that has it. Failures are shown as one notification. */
export async function setWarm(address, on) {
  const under = descendants(terminals(), address).filter((k) => (on ? keepable(k) : k.labels?.[KEEP]));
  const label = async (t) => {
    try {
      return await hc(["label", t, `${KEEP}=${on ? "1" : ""}`]);
    } catch (e) {
      return { code: 1, stderr: String(e.message ?? e) };
    }
  };
  const results = await Promise.all([address, ...under.map((k) => k.address)].map(label));
  const failed = results.filter((r, i) => r.code !== 0 && !(i > 0 && GONE.has(r.code)));
  if (failed.length) {
    const body = [...new Set(failed.map((r) => (r.stderr || r.stdout || "").trim()))].join("\n");
    notify({ title: "Couldn't change keep cache warm", body, level: "error" });
  }
}

/** The terminals (terminals() entries) where keeping warm gave up and nobody
 *  was told yet. `seen` maps an address to the failure already reported, and
 *  is updated: each failure comes back once. */
export function newWarmFailures(terms, seen) {
  return terms.filter((k) => {
    const stamp = k.labels?.[FAILED];
    if (!stamp || seen[k.address] === stamp) return false;
    seen[k.address] = stamp;
    return true;
  });
}
