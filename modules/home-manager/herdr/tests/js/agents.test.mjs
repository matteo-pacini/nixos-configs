import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { APPS, atPrompt, fromShell, agentVersion, restartAgent, startAgent, typeAtPrompt, quitAgent, closeAgent, endAgent, clearFloat } from "../../lib/agents.js";

// `hc get --json` shapes, as hc reports them (paths trimmed).
const shellAtPrompt = { pid: 71910, argv: ["zsh", "-l"], state: "live", foreground: { pid: 71910, argv: ["zsh", "-l"] } };
const agentInShell = { pid: 1955, argv: ["zsh"], state: "live", foreground: { pid: 3836, argv: [".claude-wrapped_", "--resume", "73c4"] } };
const agentIsProgram = { pid: 16538, argv: ["claude"], state: "live", foreground: { pid: 16538, argv: [".claude-wrapped_"] } };
const otherInShell = { pid: 34292, argv: ["zsh", "-l"], foreground: { pid: 34552, argv: ["caffeinate", "-d", "-i"] } };
// `sh -c "claude; exec sh"`: the agent shares the script's group, so the
// foreground is the script itself until it execs the shell.
const agentInScript = { pid: 500, argv: ["/bin/sh", "-c", "claude; exec sh"], foreground: { pid: 500, argv: ["/bin/sh", "-c", "claude; exec sh"] } };
const scriptWithoutShell = { pid: 501, argv: ["sh", "-c", "claude"], foreground: { pid: 501, argv: ["sh", "-c", "claude"] } };

test("atPrompt: only a shell with nothing running in it", () => {
  assert.equal(atPrompt(shellAtPrompt), true);
  assert.equal(atPrompt(agentInShell), false);
  assert.equal(atPrompt(agentIsProgram), false);
  assert.equal(atPrompt(agentInScript), false, "a `sh -c` script isn't a prompt");
});

test("fromShell: the agent's terminal outlives it", () => {
  assert.equal(fromShell(agentInShell), true);
  assert.equal(fromShell(otherInShell), true);
  assert.equal(fromShell(agentInScript), true);
  assert.equal(fromShell(agentIsProgram), false, "quitting it would end the terminal");
  assert.equal(fromShell(scriptWithoutShell), false, "no `exec sh` after the agent");
});

test("agentVersion: outdated only once the installed version is known and newer", () => {
  const spawned = [];
  const cx = { spawn: (f) => spawned.push(f), notify() {} };
  const labels = { "agent.version": "2.1.300", "claude.session": "abc" };
  mock({});
  let v = agentVersion("claude-code", "nexus/t3", labels, cx);
  assert.deepEqual([v.running, v.latest, v.outdated, v.session], ["2.1.300", null, false, "abc"]);
  assert.equal(spawned.length, 1, "reads the installed version in the background");
  // Not an agent: nothing to read.
  v = agentVersion("zsh", "t1", labels, cx);
  assert.deepEqual([v.app, v.running, v.outdated, v.session], [undefined, null, false, undefined]);
});

test("agentVersion: reads the installed version on the agent's machine", async () => {
  let spawned;
  const cx = { spawn: (f) => (spawned = f), notify() {} };
  mock({ exec: async () => ({ code: 0, stdout: "/nix/store/0abc-codex-0.99.1/bin/codex\n" }) });
  agentVersion("codex", "brightfalls/t9", { "agent.version": "0.98.0" }, cx);
  await spawned(cx);
  assert.deepEqual(calls[0][3], { on: "brightfalls" });
  const v = agentVersion("codex", "brightfalls/t9", { "agent.version": "0.98.0", "codex.session": "s1" }, cx);
  assert.deepEqual([v.latest, v.outdated, v.session], ["0.99.1", true, "s1"]);
});

test("restartAgent: quits, waits for the prompt, resumes the session", async () => {
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : agentInShell) };
      if (args[0] === "send" && args[2] === "/exit") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
    terminals: () => [],
    notify: () => assert.fail("no error expected"),
  });
  await restartAgent("t1", APPS["claude-code"], "sess-1");
  const sends = calls.filter(([n, a]) => n === "hc" && a[0] === "send").map(([, a]) => a[2]);
  assert.deepEqual(sends, ["/exit", "claude --resume sess-1"]);
});

// The quit clears the keep-cache-warm switch (scripts/claude-session.sh), on
// the terminal and its branch, so a restart has to put it back. `labelled`
// plays that hook: the label is gone once the agent has quit. `terms` is
// terminals() as the app saw it before the restart.
function restartWith(labels, { quits = true, terms = [] } = {}) {
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : { ...agentInShell, labels }) };
      if (args[0] === "send" && args[2] === "/exit") quit = quits;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
    terminals: () => terms,
    notify: () => {},
  });
  return restartAgent("t1", APPS["claude-code"], "sess-1");
}
const hcCalls = (verb) => calls.filter(([n, a]) => n === "hc" && a[0] === verb).map(([, a]) => a);

test("restartAgent: a session kept warm is kept warm after the restart", async () => {
  await restartWith({ "agent.keep_warm": "1", "claude.session": "sess-1", "agent.cache_ttl": "1h" });
  assert.deepEqual(hcCalls("label"), [["label", "t1", "agent.keep_warm=1"]], "the switch, with its value, and nothing else");
  const order = calls.filter(([n]) => n === "hc").map(([, a]) => a.slice(0, 3).join(" "));
  assert.ok(order.indexOf("label t1 agent.keep_warm=1") > order.indexOf("send t1 claude --resume sess-1"),
    "set after the resume, once the quitting session's hook has cleared it");
  assert.ok(order.indexOf("label t1 agent.keep_warm=1") > order.indexOf("send t1 /exit"));
});

test("restartAgent: the sub-agents that were kept warm are kept warm after it", async () => {
  const terms = [
    { address: "t1", report: { app: "claude-code" }, state: "live", labels: { "agent.keep_warm": "1" } },
    { address: "t4", report: { app: "claude-code" }, parent: "t1", state: "live", labels: { "agent.keep_warm": "1" } },
    { address: "t5", parent: "t4", state: "live", labels: {} },
    { address: "nexus/t6", report: { app: "claude-code" }, parent: "t5", state: "live", labels: { "agent.keep_warm": "1" } },
    { address: "t7", report: { app: "claude-code" }, parent: "t1", state: "live", labels: { "agent.cache_ttl": "1h" } },
    { address: "t8", report: { app: "claude-code" }, parent: "t2", state: "live", labels: { "agent.keep_warm": "1" } },
  ];
  await restartWith({ "agent.keep_warm": "1", "claude.session": "sess-1" }, { terms });
  assert.deepEqual(hcCalls("label"), [
    ["label", "t1", "agent.keep_warm=1"],
    ["label", "t4", "agent.keep_warm=1"],
    ["label", "nexus/t6", "agent.keep_warm=1"],
  ], "the ones that had it, at any depth; not t7, turned off by hand, nor another agent's t8");
  const order = calls.filter(([n]) => n === "hc").map(([, a]) => a.slice(0, 3).join(" "));
  assert.ok(order.indexOf("label t4 agent.keep_warm=1") > order.indexOf("send t1 claude --resume sess-1"));
  await restartWith({ "claude.session": "sess-1" }, { terms });
  assert.deepEqual(hcCalls("label").map((a) => a[1]), ["t4", "nexus/t6"], "with the agent's own switch off too");
});

test("restartAgent: a session that wasn't kept warm stays off", async () => {
  await restartWith({ "claude.session": "sess-1", "agent.cache_ttl": "1h" });
  assert.deepEqual(hcCalls("label"), []);
  await restartWith({ "agent.keep_warm": "", "claude.session": "sess-1" });
  assert.deepEqual(hcCalls("label"), [], "an empty label is off");
  await restartWith(undefined);
  assert.deepEqual(hcCalls("label"), [], "a terminal with no labels");
});

test("restartAgent: the switch isn't set on a terminal whose agent didn't quit", async () => {
  await restartWith({ "agent.keep_warm": "1", "claude.session": "sess-1" }, { quits: false });
  assert.deepEqual(hcCalls("label"), [], "the session still runs with its switch as it was");
  assert.deepEqual(hcCalls("send").map((a) => a[2]), ["/exit"], "and nothing is resumed");
});

test("restartAgent: only Claude Code carries a switch over", async () => {
  assert.deepEqual(APPS["claude-code"].keeps, ["agent.keep_warm"]);
  for (const id of Object.keys(APPS).filter((k) => k !== "claude-code")) assert.equal(APPS[id].keeps, undefined, id);
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : { ...agentInShell, labels: { "agent.keep_warm": "1" } }) };
      if (args[0] === "send" || args[0] === "keys") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
    terminals: () => [],
    notify: () => {},
  });
  await restartAgent("t1", APPS.codex ?? APPS.opencode, "sess-1");
  assert.deepEqual(hcCalls("label"), []);
});

test("restartAgent: answers Claude's background-work prompt with Enter", async () => {
  let asked = false, quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : agentInShell) };
      if (args[0] === "read") { asked = true; return { code: 0, stdout: "Background work is running. Exit?" }; }
      if (args[0] === "keys" && args[2] === "enter") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
    terminals: () => [],
    notify: () => assert.fail("no error expected"),
  });
  await restartAgent("t1", APPS["claude-code"], "sess-1");
  assert.equal(asked, true);
  assert.deepEqual(calls.filter(([n, a]) => n === "hc" && a[0] === "keys").length, 1, "Enter pressed once");
  assert.equal(calls.at(-1)[1].at(-1), "claude --resume sess-1");
});

test("restartAgent: opencode quits with a key, not pasted text", async () => {
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : agentInShell) };
      if (args[0] === "keys") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
    terminals: () => [],
    notify: () => assert.fail("no error expected"),
  });
  await restartAgent("t1", APPS.opencode, "ses_9");
  assert.deepEqual(calls.find(([n, a]) => n === "hc" && a[0] === "keys")[1], ["keys", "t1", "ctrl+c"]);
});

test("restartAgent: refuses an agent that is the terminal's own program", async () => {
  const errors = [];
  mock({
    hc: async () => ({ code: 0, stdout: JSON.stringify(agentIsProgram) }),
    notify: (n) => errors.push(n.body),
  });
  await restartAgent("t1", APPS["claude-code"], "sess-1");
  assert.deepEqual(errors, ["it isn't running from a shell"]);
  assert.equal(calls.some(([n, a]) => n === "hc" && a[0] === "send"), false, "never told it to quit");
});

test("typeAtPrompt: waits for the prompt, then types the agent quoted", async () => {
  const shellStarting = { pid: 71910, argv: ["zsh"], foreground: null };
  const gets = [shellStarting, shellAtPrompt];
  mock({
    hc: (args) => (args[0] === "get" ? { code: 0, stdout: JSON.stringify(gets.shift()) } : { code: 0, stdout: "", stderr: "" }),
    exec: () => ({ code: 0 }),
  });
  await typeAtPrompt("nexus/t7", ["claude", "--model", "it's"], "Claude Code");
  const hcCalls = calls.filter((c) => c[0] === "hc").map((c) => c[1]);
  assert.deepEqual(hcCalls, [
    ["get", "nexus/t7", "--json"],
    ["get", "nexus/t7", "--json"],
    ["send", "nexus/t7", "claude --model 'it'\\''s'"],
  ]);
});

test("typeAtPrompt: never types into a terminal that isn't at a prompt", async () => {
  mock({
    hc: (args) => (args[0] === "get" ? { code: 0, stdout: JSON.stringify(agentIsProgram) } : { code: 0 }),
    exec: () => ({ code: 0 }),
    notify: () => null,
  });
  await typeAtPrompt("t9", ["codex"], "Codex");
  assert.equal(calls.some((c) => c[0] === "hc" && c[1][0] === "send"), false);
  assert.equal(calls.filter((c) => c[0] === "notify").length, 1);
});

test("startAgent: types into the shell it opened, not another terminal that came up meanwhile", async () => {
  const panes = [{ terminal: "t1", tab: "a" }], terms = [{ address: "t1" }], tabs = [{ id: "a" }];
  mock({
    spaces: () => [{ id: "s", tabs }, { id: "s2", tabs: [{ id: "x" }] }], panes: () => panes, terminals: () => terms, run: () => {},
    hc: (args) => (args[0] === "get" ? { code: 0, stdout: JSON.stringify(shellAtPrompt) } : { code: 0, stdout: "", stderr: "" }),
    exec: () => {
      if (!panes.some((p) => p.terminal === "t2")) panes.push({ terminal: "t2", tab: "x" });
      else { panes.push({ terminal: "t3", tab: "b" }); tabs.push({ id: "b" }); }
      return { code: 0 };
    },
  });
  await startAgent("s", "/w", ["claude"], "Claude Code");
  assert.deepEqual(calls.filter(([n]) => n === "run"), [["run", "tab.new", { space: "s", folder: "/w" }]]);
  assert.deepEqual(calls.filter(([n, a]) => n === "hc" && a[0] === "send").map(([, a]) => a), [["send", "t3", "claude"]]);
});

test("startAgent: says so when no shell opens", async () => {
  mock({ spaces: () => [{ id: "s", tabs: [] }], panes: () => [], terminals: () => [], run: () => {}, exec: () => ({ code: 0 }), notify: () => null });
  await startAgent("s", "/w", ["codex"], "Codex");
  assert.equal(calls.filter(([n]) => n === "notify").length, 1);
});

// `hc get t1t5 --json` of a sub-agent hc started as `claude …` (argv and
// labels trimmed): the agent is the terminal's own program, mid-turn.
const subAgentWorking = {
  address: "t1t5", argv: ["claude", "--model", "opus", "--", "You are a build lead."], die_with_parent: true, exit_code: null,
  foreground: { argv: ["/nix/store/p9j9-claude-code-2.1.332/bin/.claude-wrapped_", "--model", "opus", "--", "You are a build lead."], name: ".claude-wrapped", pid: 2805540 },
  labels: { "agent.cache_ttl": "1h", "claude.session": "37e0169f" }, name: "build-close", parent: "t1q6", pid: 2805540,
  reason: null, state: "live", status: { app: "claude-code", state: "working" },
};
const NOT_FOUND = { code: 3, stdout: "", stderr: '{"error":{"hint":"see `hc ls --all`","kind":"not_found","message":"no terminal \\"t1t5\\""}}' };
const hcVerbs = () => calls.filter(([n]) => n === "hc").map(([, a]) => a.join(" "));

// An hc that `quit` turns from `before` into `after` (an `hc get` JSON or a
// result); `asks` puts Claude's background-work prompt on its screen.
function quitting(before, after, { asks = false } = {}) {
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") {
        const t = quit ? after : before;
        return t.code ? t : { code: 0, stdout: JSON.stringify(t) };
      }
      if (args[0] === "read") return { code: 0, stdout: asks ? "Background work is running" : "" };
      if ((args[0] === "send" || args[0] === "keys") && !asks) quit = true;
      if (args[0] === "keys" && args[2] === "enter") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: async () => ({ code: 0, stdout: "" }),
  });
}

test("quitAgent: a working agent is stopped before it's told to quit", async () => {
  quitting({ ...agentInShell, status: { app: "claude-code", state: "working" } }, shellAtPrompt);
  assert.deepEqual(await quitAgent("t1", APPS["claude-code"]), { ended: false });
  assert.deepEqual(hcVerbs(), ["get t1 --json", "interrupt t1", "send t1 /exit", "get t1 --json"]);
});

test("quitAgent: `working` overrides what hc reports", async () => {
  quitting(agentInShell, shellAtPrompt);
  await quitAgent("t1", APPS["claude-code"], { working: true });
  assert.ok(hcVerbs().includes("interrupt t1"));
  quitting({ ...agentInShell, status: { app: "claude-code", state: "working" } }, shellAtPrompt);
  await quitAgent("t1", APPS["claude-code"], { working: false });
  assert.ok(!hcVerbs().includes("interrupt t1"));
});

test("quitAgent: Codex quits mid-turn, so it isn't interrupted", async () => {
  quitting({ ...agentInShell, status: { app: "codex", state: "working" } }, shellAtPrompt);
  await quitAgent("t9b", APPS.codex);
  assert.deepEqual(hcVerbs().slice(0, 2), ["get t9b --json", "send t9b /quit"]);
});

test("quitAgent: an agent that is its terminal's own program ends the terminal", async () => {
  quitting(subAgentWorking, { ...subAgentWorking, state: "finished", foreground: undefined, exit_code: 0, reason: "exited" });
  assert.deepEqual(await quitAgent("t1t5", APPS["claude-code"]), { ended: true });
  quitting(subAgentWorking, NOT_FOUND);
  assert.deepEqual(await quitAgent("t1t5", APPS["claude-code"]), { ended: true }, "already removed");
});

test("quitAgent: answers Claude's background-work prompt with Enter, once", async () => {
  quitting(agentInShell, shellAtPrompt, { asks: true });
  await quitAgent("t1", APPS["claude-code"]);
  assert.deepEqual(hcVerbs().filter((c) => c.startsWith("keys")), ["keys t1 enter"]);
});

test("quitAgent: nothing to quit is `gone`", async () => {
  for (const t of [shellAtPrompt, NOT_FOUND, { ...subAgentWorking, state: "finished" }]) {
    quitting(t, t);
    await assert.rejects(quitAgent("t1", APPS["claude-code"]), { message: "gone" });
    assert.deepEqual(hcVerbs(), ["get t1 --json"], "never told anything");
  }
});

test("quitAgent: one still running after 30 s times out", async () => {
  mock({
    hc: async (args) => (args[0] === "get" ? { code: 0, stdout: JSON.stringify(agentInShell) } : { code: 0, stdout: "" }),
    exec: async () => ({ code: 0 }),
  });
  await assert.rejects(quitAgent("t1", APPS["claude-code"]), { code: "timeout" });
  assert.equal(calls.filter(([n, c]) => n === "exec" && c === "sleep").length, 60);
});

// Runs closeAgent's and endAgent's script for real, with a fake hc on PATH
// keeping each terminal's state in a file: live, dying (killed, not ended
// yet: the first `rm` fails), finished. `fail` names a terminal whose kill
// fails as hc reports a disconnected machine.
function fakeHc(states, fail = "") {
  const dir = mkdtempSync(join(tmpdir(), "fake-hc-"));
  writeFileSync(join(dir, "hc"), `#!/bin/sh
d=$FAKE_HC; echo "$*" >> "$d/log"; f="$d/$(printf %s "$2" | tr / _)"
case $1 in
  kill) [ "$2" = "$FAIL" ] && { echo '{"error":{"hint":"","kind":"unreachable","message":"nexus is not connected"}}' >&2; exit 1; }
    [ -e "$f" ] || exit 3; [ "$(cat "$f")" = live ] || exit 11; echo dying > "$f" ;;
  rm) [ -e "$f" ] || exit 3
    case $(cat "$f") in finished) rm "$f" ;; dying) echo finished > "$f"; exit 11 ;; *) exit 10 ;; esac ;;
  get) [ -e "$f" ] || exit 3 ;;
esac
`, { mode: 0o755 });
  for (const [a, s] of Object.entries(states)) writeFileSync(join(dir, a.replace("/", "_")), s);
  const env = { ...process.env, PATH: `${dir}:${process.env.PATH}`, FAKE_HC: dir, FAIL: fail };
  return {
    exec: async (cmd, args) => {
      if (cmd === "sleep") return { code: 0 };
      const r = spawnSync(cmd, args, { env, encoding: "utf8" });
      return { code: r.status, stdout: r.stdout, stderr: r.stderr };
    },
    log: () => (existsSync(join(dir, "log")) ? readFileSync(join(dir, "log"), "utf8").trim().split("\n") : []),
    left: (a) => existsSync(join(dir, a.replace("/", "_"))),
  };
}

// terminals() around the agent t1: t2 under it (and t3 under t2), t4 under
// it already finished, t5 another agent's.
const tree = [
  { address: "t1", state: "live", report: { app: "claude-code" } },
  { address: "t2", parent: "t1", state: "live", report: { app: "claude-code" } },
  { address: "t3", parent: "t2", state: "live" },
  { address: "t4", parent: "t1", state: "finished" },
  { address: "t5", parent: "t0", state: "live" },
];

test("closeAgent: kills the agent, then removes it and everything under it, finished too", async () => {
  // t2 and t3 end with t1 (die_with_parent).
  const h = fakeHc({ t1: "live", t2: "dying", t3: "dying", t4: "finished", t5: "live" });
  mock({ exec: h.exec, terminals: () => tree });
  await closeAgent("t1");
  assert.equal(calls.filter(([n]) => n === "exec").length, 1, "one script, so it can't stop halfway");
  const log = h.log();
  assert.deepEqual(log.filter((l) => l.startsWith("kill")), ["kill t1"]);
  assert.ok(log.indexOf("kill t1") < log.indexOf("rm t1"), "removed once killed");
  assert.equal(log.filter((l) => l === "rm t1").length, 2, "rm retried until the kill landed");
  for (const a of ["t1", "t2", "t3", "t4"]) assert.equal(h.left(a), false, a);
  assert.equal(h.left("t5"), true, "not another agent's");
});

test("closeAgent: an agent that has already ended is just removed", async () => {
  const h = fakeHc({ t1: "finished" });
  mock({ exec: h.exec, terminals: () => [{ address: "t1", state: "finished" }] });
  await closeAgent("t1");
  assert.equal(h.left("t1"), false);
});

test("closeAgent: a failed kill changes nothing and says why", async () => {
  const h = fakeHc({ "nexus/t4k": "live", "nexus/t4m": "finished" }, "nexus/t4k");
  mock({ exec: h.exec, terminals: () => [{ address: "nexus/t4k", state: "live" }, { address: "nexus/t4m", parent: "nexus/t4k", state: "finished" }] });
  await assert.rejects(closeAgent("nexus/t4k"), { message: "hc kill failed: nexus is not connected" });
  assert.deepEqual(h.log(), ["kill nexus/t4k"], "nothing removed");
});

test("closeAgent: a sub-agent whose parent lives is killed but kept, for the parent's `hc read`", async () => {
  // hc types "<hc>t2 … exited (exit 129). Read: hc read t2</hc>" into t1:
  // removing t2 would leave that read with "no terminal".
  const h = fakeHc({ t1: "live", t2: "live", t3: "dying" });
  mock({ exec: h.exec, terminals: () => tree });
  await closeAgent("t2");
  const log = h.log();
  assert.deepEqual(log.filter((l) => l.startsWith("kill")), ["kill t2"]);
  assert.ok(!log.includes("rm t2"), "not removed");
  assert.equal(h.left("t2"), true, "its record stays, ended");
  assert.equal(h.left("t3"), false, "what was under it goes: its notes went to t2");
  assert.equal(h.left("t1"), true);
});

test("closeAgent: a sub-agent whose parent has ended is removed", async () => {
  const h = fakeHc({ t2: "live" });
  mock({ exec: h.exec, terminals: () => [{ address: "t1", state: "finished" }, { address: "t2", parent: "t1", state: "live" }] });
  await closeAgent("t2");
  assert.equal(h.left("t2"), false);
});

test("endAgent: quit leaves the agent's shell, and ends the sub-agents that would outlive it", async () => {
  const h = fakeHc({ t1: "live", t2: "live", t3: "live", t4: "finished" });
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return { code: 0, stdout: JSON.stringify(quit ? shellAtPrompt : agentInShell) };
      if (args[0] === "send") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: h.exec, terminals: () => tree,
  });
  await endAgent("t1", "quit");
  // Their exit notes go to t1: the agent, not the shell left after it.
  assert.ok(calls.findIndex(([n, c]) => n === "exec" && c === "sh") < calls.findIndex(([n, a]) => n === "hc" && a[0] === "send"), "sub-agents first");
  assert.deepEqual(h.log().filter((l) => l.startsWith("kill")), ["kill t2", "kill t3"]);
  assert.equal(h.left("t1"), true, "its terminal stays, at the shell");
  assert.ok(!h.log().some((l) => l.endsWith(" t1")), "and isn't touched");
  assert.equal(h.left("t2") || h.left("t3"), false);
});

test("endAgent: quitting an agent that was its terminal's program removes the terminal", async () => {
  const h = fakeHc({ t1t5: "finished" });
  let quit = false;
  mock({
    hc: async (args) => {
      if (args[0] === "get") return quit ? NOT_FOUND : { code: 0, stdout: JSON.stringify(subAgentWorking) };
      if (args[0] === "send") quit = true;
      return { code: 0, stdout: "" };
    },
    exec: h.exec, terminals: () => [{ address: "t1t5", parent: "t1q6", state: "live", report: { app: "claude-code" } }],
  });
  await endAgent("t1t5", "quit");
  assert.deepEqual(h.log(), ["rm t1t5"]);
});

const float = (address, over, program = { shell: true, name: "zsh" }) => ({ address, state: "live", labels: { "workbench.float": over }, program });

test("closeAgent: the floating shells of the agent and its sub-agents end too, whatever runs in them", async () => {
  const h = fakeHc({ t1: "live", t2: "live", t3: "live", t4: "finished", t5: "live", t7: "live", t8: "live", t9: "live" });
  mock({ exec: h.exec, terminals: () => [...tree, float("t7", "t1", { shell: false, name: "node" }), float("t8", "t2"), float("t9", "t5")] });
  await closeAgent("t1");
  assert.deepEqual([h.left("t7"), h.left("t8"), h.left("t9")], [false, false, true]);
});

test("clearFloat: nothing while the agent lives; an idle one ends; a running one gets a row in a space of its machine", async () => {
  const spaces = () => [{ id: "s1", machine: null }, { id: "nexus/s2", machine: "nexus" }];
  const go = async (k, agentLives) => {
    const h = fakeHc({ [k.address]: "live" });
    mock({ exec: h.exec, spaces, terminals: () => [k], hc: (args) => (args[0] !== "get" ? { code: 0, stdout: "" } : agentLives ? { code: 0, stdout: JSON.stringify({ state: "live" }) } : { code: 3, stdout: "" }) });
    await clearFloat(k, "nexus/t1");
    return [h.left(k.address), calls.filter(([n, a]) => n === "hc" && a[0] === "label").map(([, a]) => a)];
  };
  assert.deepEqual(await go(float("nexus/t7", "t1"), true), [true, []]);
  assert.deepEqual(await go(float("nexus/t7", "t1"), false), [false, []]);
  const [left, [label]] = await go(float("nexus/t7", "t1", { shell: false, name: "node" }), false);
  assert.equal(left, true);
  assert.deepEqual(label.slice(0, 4), ["label", "nexus/t7", "workbench.float=", "herdr.space=s2"]);
  assert.match(label[4], /^herdr\.tab=tb[0-9a-f]+$/);
});

test("endAgent: close is closeAgent", async () => {
  const h = fakeHc({ t1: "live", t2: "dying", t3: "dying", t4: "finished" });
  mock({ exec: h.exec, terminals: () => tree });
  await endAgent("t1", "close");
  assert.deepEqual(h.log().filter((l) => l.startsWith("kill")), ["kill t1"]);
  assert.equal(calls.some(([n]) => n === "hc"), false, "no quit");
});
