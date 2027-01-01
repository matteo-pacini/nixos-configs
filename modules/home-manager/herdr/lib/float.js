// An agent's floating shell: a shell in its folder, shown in a dialog over the
// agent's terminal. Each agent has at most one, made the first time it is
// asked for. Hiding the dialog leaves the shell running. Herdr lists it
// nowhere: it has no pane, no parent, and a label naming its agent.

import { closeOverlay, exec, hc, notify, openOverlay, panes, run, terminals } from "herdr";
import { paneCwd } from "./place.js";

/** The label on a floating shell: its agent's address, as its own machine
 *  says it. */
export const FLOAT = "workbench.float";

const machineOf = (address) => (address?.includes("/") ? address.split("/")[0] : null);

/** The address of the agent terminal `k` (a terminals() entry) floats over;
 *  null when `k` is no floating shell. */
export function floatsOver(k) {
  const own = k?.labels?.[FLOAT];
  const m = machineOf(k?.address);
  return own ? (m ? `${m}/${own}` : own) : null;
}

/** The live floating shell of the agent at `address`, among `terms`
 *  (terminals()), or null. */
export const floatOf = (address, terms) => terms.find((k) => k.state === "live" && floatsOver(k) === address) ?? null;

/** What a floating shell runs, for people: the command in front of it, or
 *  null at its prompt. `k` is its terminals() entry. */
export const floatRuns = (k) => (!k || k.program?.shell !== false ? null : k.title || k.program.name);

async function make(address) {
  const k = terminals().find((x) => x.address === address);
  const p = panes().find((x) => x.terminal === address) ?? { app: k?.report?.app, cwd: k?.cwd };
  const cwd = paneCwd(p, k?.labels), on = machineOf(address);
  const r = await hc(["run", "--bg", "--json", "--no-parent", "--no-notify", ...(on ? ["--on", on] : []), ...(cwd ? ["--cwd", cwd] : []),
    "--label", `${FLOAT}=${address.split("/").pop()}`]);
  if (r.code !== 0) throw new Error(r.stderr.trim() || r.stdout.trim());
  // A dialog on a terminal the app doesn't list yet would stay empty.
  for (let i = 0; i < 50; i++) {
    const made = floatOf(address, terminals());
    if (made) return made.address;
    await exec("sleep", ["0.1"]);
  }
  throw new Error("it didn't start");
}

let making = false;

/** Shows the floating shell of the agent at `address`, making it first when
 *  there is none. It has the keyboard at once; Esc goes to it, and a click
 *  beside it hides it. */
export async function openFloat(address) {
  if (making) return;
  making = true;
  try {
    const terminal = floatOf(address, terminals())?.address ?? (await make(address));
    openOverlay({
      kind: "dialog", width: 860, height: 520,
      layout: { type: "column", children: [
        { type: "block", size: { px: 34 }, content: { mod: "float-bar", props: { terminal, agent: address } } },
        { type: "block", content: { terminal } },
      ] },
    });
  } catch (e) {
    notify({ title: "Couldn't open a floating shell", body: String(e.message ?? e), level: "error" });
  } finally {
    making = false;
  }
}

/** Gives the floating shell `terminal` a row of its own in the shown space,
 *  after its agent's, and shows it. `overlay`: the dialog it is in. */
export async function ownRow(terminal, overlay) {
  const unlabelled = hc(["label", terminal, `${FLOAT}=`]);
  run("terminal.keep", { terminal, place: "tab" });
  const r = await unlabelled;
  if (r.code !== 0) notify({ title: "Couldn't give it its own row", body: r.stderr || r.stdout, level: "error" });
  if (overlay) closeOverlay(overlay);
}
