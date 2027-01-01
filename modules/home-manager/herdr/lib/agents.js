// Coding agents that can be restarted on the version installed on their
// machine, resuming the same session: space-tree's "Restart on" menu item and
// pane-header's OUTDATED button. The running version and session id are
// terminal labels the agents set themselves (scripts/claude-statusline.sh,
// scripts/codex-labels.sh, scripts/opencode-labels.js).

import { exec, hc, notify, panes, run, spaces, terminals } from "herdr";
import { FLOAT, floatOf, floatRuns } from "./float.js";
import { cmpVersion } from "./version.js";
import { KEEP, descendants } from "./warm.js";

// By the app herdr reports: the command on PATH, the package name in its store
// path, the label holding the session, how to quit (text to send, or `keys:`
// to press) and resume one, the screen text of a prompt quitting can raise
// instead, which Enter answers, and the labels a restart sets again (`keeps`).
// opencode takes pasted text as a prompt, so it's quit with a key. Claude asks
// before quitting with background work running; Enter takes its default, "Exit
// and stop tasks". Its "Move to background" would keep the old version running
// in a daemon under a forked session, so the resume would only reattach to it.
export const APPS = {
  "claude-code": { name: "Claude Code", bin: "claude", pkg: "claude-code", session: "claude.session", quit: "/exit", resume: "claude --resume", asks: "Background work is running", keeps: [KEEP] },
  codex: { name: "Codex", bin: "codex", pkg: "codex", session: "codex.session", quit: "/quit", resume: "codex resume" },
  opencode: { name: "opencode", bin: "opencode", pkg: "opencode", session: "opencode.session", quit: "keys:ctrl+c", resume: "opencode -s" },
};

// Installed versions, `${machine}:${app}` -> { version, at }, re-read at most
// once a minute.
const installed = new Map();
const INSTALLED_MS = 60000;
// The command's store path, or for a wrapper script (opencode's launcher)
// the package path it execs.
const INSTALLED = `p=$(readlink -f /etc/profiles/per-user/"$USER"/bin/"$1" 2>/dev/null || readlink -f "$(command -v "$1")")
case "$p" in *-"$2"-[0-9]*) echo "$p" ;; *) grep -a -o -m1 -E "/nix/store/[a-z0-9]+-$2-[0-9][0-9.]*/" "$p" ;; esac`;

/** The installed version of `app` (an APPS entry) on `machine` (null: this
 *  one), or null until read; reading it notifies `cx`. */
export function installedVersion(machine, app, cx) {
  const key = `${machine ?? ""}:${app.pkg}`;
  const known = installed.get(key);
  if (!known || Date.now() - known.at > INSTALLED_MS) {
    installed.set(key, { version: known?.version ?? null, at: Date.now() });
    cx.spawn(async (cx) => {
      const r = await exec("sh", ["-c", INSTALLED, "installed", app.bin, app.pkg], { on: machine }).catch(() => null);
      const version = new RegExp(`-${app.pkg}-(\\d[\\d.]*)/`).exec(r?.stdout ?? "")?.[1] ?? null;
      installed.set(key, { version, at: Date.now() });
      cx.notify();
    });
  }
  return known?.version ?? null;
}

/** For the agent `appKey` (an APPS key, or anything else for a non-agent) in
 *  the terminal at `address` (`machine/t7` when remote) with terminal `labels`:
 *  { app, running, latest, outdated, session }. `latest` is null until the
 *  installed version is read (see installedVersion). */
export function agentVersion(appKey, address, labels, cx) {
  const app = APPS[appKey];
  const running = app ? labels?.["agent.version"] : null;
  const machine = address?.includes("/") ? address.split("/")[0] : null;
  const latest = running ? installedVersion(machine, app, cx) : null;
  const outdated = Boolean(latest) && cmpVersion(running, latest) < 0;
  return { app, running, latest, outdated, session: app ? labels?.[app.session] : undefined };
}

// The terminal's program has to be a shell that outlives the agent: an
// interactive one, which runs the agent in its own process group (hc's
// foreground is then another process), or a `sh -c "agent; exec sh"`, whose
// agent shares its group (the foreground is the script until it execs the
// shell). Quitting an agent that is the terminal's own program would end the
// terminal, and the resume would have no shell to type into.
// `t` is `hc get <terminal> --json`.
const SHELLS = /^-?(sh|bash|zsh|fish|dash|ksh)$/;
const isShell = (argv) => SHELLS.test((argv?.[0] ?? "").split("/").pop());
const isScript = (argv) => argv.slice(1).some((a) => /^-[a-z]*c[a-z]*$/.test(a));
/** The terminal's shell is at its prompt: nothing runs in it. */
export const atPrompt = (t) => t.foreground?.pid === t.pid && isShell(t.foreground.argv) && !isScript(t.foreground.argv);
/** What runs in the terminal was started from a shell that will outlive it. */
export const fromShell = (t) => isShell(t.argv) && Boolean(t.foreground) && (t.foreground.pid !== t.pid
  || (isShell(t.foreground.argv) && /;\s*exec\s+\S*sh\b[^;]*$/.test(t.foreground.argv.at(-1))));

// Bare words stay bare, so the typed line reads as a person would type it.
const quote = (a) => (/^[\w@%+=:,./#-]+$/.test(a) ? a : `'${a.replace(/'/g, "'\\''")}'`);

/** Types `argv` at the prompt of `address`, a terminal whose program is an
 *  interactive shell, once the shell is up. The agent then starts as if typed
 *  by hand: after the shell's startup and prompt hooks (direnv's dev shell),
 *  and it leaves the shell behind when it exits. Failures are shown as a
 *  notification. */
export async function typeAtPrompt(address, argv, name) {
  try {
    let up = false;
    for (let i = 0; i < 40 && !up; i++) {
      const r = await hc(["get", address, "--json"]);
      up = r.code === 0 && atPrompt(JSON.parse(r.stdout));
      if (!up) await exec("sleep", ["0.25"]);
    }
    if (!up) throw new Error("its shell didn't start");
    const r = await hc(["send", address, argv.map(quote).join(" ")]);
    if (r.code !== 0) throw new Error(r.stderr.trim());
  } catch (e) {
    notify({ title: `Couldn't start ${name}`, body: String(e.message ?? e), level: "error" });
  }
}

/** Starts a shell in `folder`, in space `id`, on screen, and types `argv`, the
 *  agent called `name`, at its prompt (typeAtPrompt). */
export async function startAgent(id, folder, argv, name) {
  const before = new Set(terminals().map((k) => k.address));
  run("tab.new", { space: id, folder });
  // The app lists the new terminal a moment later.
  for (let i = 0; i < 50; i++) {
    const tabs = spaces().find((s) => s.id === id)?.tabs ?? [];
    const made = panes().find((p) => p.terminal && !before.has(p.terminal) && tabs.some((c) => c.id === p.tab));
    if (made) return typeAtPrompt(made.terminal, argv, name);
    await exec("sleep", ["0.1"]);
  }
  notify({ title: `Couldn't start ${name}`, body: "its shell didn't open", level: "error" });
}

// hc's exit codes for a terminal that is gone (not_found) or has ended (finished).
const GONE = new Set([3, 11]);

// `hc get <address> --json`, or null when the terminal is gone or has ended.
async function getLive(address) {
  const r = await hc(["get", address, "--json"]);
  if (GONE.has(r.code)) return null;
  if (r.code !== 0) throw new Error(r.stderr.trim());
  const t = JSON.parse(r.stdout);
  return t.state === "live" ? t : null;
}

/** Quits the agent `app` (an APPS entry) in `address` the way a person would:
 *  stops its turn first when it is working (`working`, else as hc reports it;
 *  not Codex, whose quit runs mid-turn), sends `app.quit`, answers the prompt
 *  quitting can raise (when its screen shows `app.asks`) with Enter, and waits
 *  up to 30 s for its shell's prompt or, for an agent that is its terminal's
 *  own program, for the terminal to end. Resolves to `{ ended }`: the
 *  terminal ended with it. Throws Error("gone") when there is nothing to quit
 *  (the terminal is gone, has ended or is at its prompt), and an Error with
 *  `code` "timeout" when it was still running after 30 s. */
export async function quitAgent(address, app, { working } = {}) {
  const t = await getLive(address);
  if (!t || atPrompt(t)) throw new Error("gone");
  if ((working ?? t.status?.state === "working") && app !== APPS.codex) await hc(["interrupt", address]);
  const quit = app.quit.startsWith("keys:") ? ["keys", address, app.quit.slice(5)] : ["send", address, app.quit];
  if ((await hc(quit)).code !== 0) throw new Error("couldn't tell it to quit");
  let asked = false;
  for (let i = 0; i < 60; i++) {
    await exec("sleep", ["0.5"]);
    const now = await getLive(address);
    if (!now) return { ended: true };
    if (atPrompt(now)) return { ended: false };
    if (app.asks && !asked && (await hc(["read", "--lines", "40", address])).stdout?.includes(app.asks)) {
      asked = (await hc(["keys", address, "enter"])).code === 0;
    }
  }
  throw Object.assign(new Error("it didn't quit"), { code: "timeout" });
}

// Of the terminals named after $1 and $2, kills the first $1, then removes
// all but the first $2. One script, so a dialog closed midway can't leave it half done
// (AGENTS.md). A terminal already gone or ended is no failure; any other kill
// failure stops it before anything is removed. `hc rm` only takes an ended
// terminal, so it is retried while a kill lands.
const CLOSE = `n=$1 keep=$2; shift 2; i=0
for t in "$@"; do
  [ "$i" -lt "$n" ] || break; i=$((i + 1))
  err=$(hc kill "$t" 2>&1 >/dev/null); c=$?
  case $c in 0|3|11) ;; *) printf '%s\\n' "$err" >&2; exit 1 ;; esac
done
i=0
for t in "$@"; do
  i=$((i + 1)); [ "$i" -gt "$keep" ] || continue
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    hc rm "$t" >/dev/null 2>&1 && break
    hc get "$t" >/dev/null 2>&1 || break
    sleep 0.2
  done
done`;

// Kills `kill` and removes them and `rm`; with `keep`, the killed ones stay,
// ended, and only `rm` is removed.
async function killAndRemove(kill, rm, { keep = false } = {}) {
  if (!kill.length && !rm.length) return;
  const r = await exec("sh", ["-c", CLOSE, "close", String(kill.length), String(keep ? kill.length : 0), ...kill, ...rm]);
  if (r.code !== 0) {
    const err = (r.stderr ?? "").trim();
    let why = err;
    try { why = JSON.parse(err).error.message; } catch {}
    throw new Error(`hc kill failed: ${why}`);
  }
}

// Every terminal under `address` in `terms`, live or finished, at any depth.
function subtree(terms, address) {
  const found = [];
  for (let i = -1; i < found.length; i++) {
    const at = i < 0 ? address : found[i].address;
    found.push(...terms.filter((k) => k.parent === at && k.address !== address && !found.includes(k)));
  }
  return found;
}

// The floating shells of the agents at `addresses`.
const floats = (terms, addresses) => addresses.map((a) => floatOf(a, terms)?.address).filter(Boolean);

/** Ends the terminal at `address`, the sub-agents under it and their floating
 *  shells (`hc kill`), and removes every terminal under it, ended ones too
 *  (`hc rm`). It removes
 *  `address` itself only when it has no live parent: a live parent gets hc's
 *  exit note, "Read: hc read <address>", so the ended terminal stays for
 *  that read, and the parent removes it as it would any helper of its own.
 *  Throws Error("hc kill failed: …") when the kill failed; then nothing was
 *  removed. A terminal that has already ended is removed, as above. */
export async function closeAgent(address) {
  const terms = terminals();
  const under = subtree(terms, address).map((k) => k.address);
  const parent = terms.find((k) => k.address === terms.find((k) => k.address === address)?.parent);
  await killAndRemove([address], under, { keep: parent?.state === "live" });
  await killAndRemove(floats(terms, [address, ...under]), []);
}

/** Ends the agent at `address`. "close" is closeAgent. "quit" ends and
 *  removes the sub-agents running under it, which would outlive it in a
 *  shell, then quits it (quitAgent), ends its floating shell and removes its
 *  own terminal when
 *  quitting ended it. Throws as those do. */
export async function endAgent(address, verb) {
  if (verb === "close") return closeAgent(address);
  const terms = terminals();
  const app = APPS[terms.find((k) => k.address === address)?.report?.app];
  const t = app && (await getLive(address));
  if (!t || atPrompt(t)) throw new Error("gone");
  const live = descendants(terms, address).map((k) => k.address);
  if (live.length) {
    // Before the quit, not after: hc types each one's exit note into this
    // terminal, where the agent takes it as a message (a turn quitAgent then
    // stops) and the shell left after a quit would run it as a command line.
    // The notes land within half a second of the kill.
    await killAndRemove(live, []);
    await exec("sleep", ["1.5"]);
  }
  const { ended } = await quitAgent(address, app);
  await killAndRemove(floats(terms, [address, ...live]), ended ? [address] : []);
}

/** Quits the agent in `address`, as quitAgent does, then resumes `session`
 *  with the version now on PATH. The labels in `app.keeps` that were set are
 *  set again, on the terminal and on the sub-agents under it that had them:
 *  quitting clears them (Claude Code's keep-cache-warm switch, on its branch,
 *  scripts/claude-session.sh), and a restart is not the person quitting.
 *  Failures are shown as a notification. hc addresses remote terminals
 *  itself, so this runs here. */
export async function restartAgent(address, app, session) {
  try {
    const r = await hc(["get", address, "--json"]);
    if (r.code !== 0) throw new Error(r.stderr.trim());
    const t = JSON.parse(r.stdout);
    if (atPrompt(t)) throw new Error("it isn't running");
    if (!fromShell(t)) throw new Error("it isn't running from a shell");
    const kept = (app.keeps ?? []).filter((k) => t.labels?.[k]).map((k) => `${k}=${t.labels[k]}`);
    const keptUnder = descendants(terminals(), address).map((k) => [k.address, (app.keeps ?? []).filter((l) => k.labels?.[l]).map((l) => `${l}=${k.labels[l]}`)]).filter(([, l]) => l.length);
    await quitAgent(address, app);
    await hc(["send", address, `${app.resume} ${session}`]);
    // Last, so the quitting session's hook, which clears them, has run.
    if (kept.length) await hc(["label", address, ...kept]);
    await Promise.all(keptUnder.map(([a, l]) => hc(["label", a, ...l])));
  } catch (e) {
    notify({ title: `Couldn't restart ${app.name}`, body: String(e.message ?? e), level: "error" });
  }
}

/** Clears up `k`, a floating shell (a terminals() entry) whose agent isn't
 *  listed as live any more. Once hc confirms the agent is gone, a shell at its
 *  prompt is ended; one running something gets a row of its own, in the first
 *  space on its machine, rather than running on unseen. */
export async function clearFloat(k, agent) {
  if (await getLive(agent)) return;
  const machine = k.address.includes("/") ? k.address.split("/")[0] : null;
  const space = spaces().find((s) => (s.machine ?? null) === machine);
  if (!floatRuns(k) || !space) return killAndRemove([k.address], []);
  await hc(["label", k.address, `${FLOAT}=`, `herdr.space=${space.id.split("/").pop()}`, `herdr.tab=tb${Math.random().toString(16).slice(2)}`]);
}
