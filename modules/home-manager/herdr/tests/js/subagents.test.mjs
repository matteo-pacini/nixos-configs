import { test } from "node:test";
import assert from "node:assert/strict";
import { subagentsLabel } from "../../claude-mods/subagents/hooks/label.js";
import { register } from "../../claude-mods/subagents/hooks/register.ts";

// AgentInfo as $.agent.list() gives it, cut to what the module reads and a
// few fields beside.
const agent = (id, status, startTime, more = {}) => ({
  id, description: `Task ${id}`, type: "Explore", status, startTime, kind: "local_agent", taskStatus: "running", label: "", cwd: "/w", tokenCount: 0, ...more,
});

test("subagentsLabel: the ones still going, oldest first", () => {
  const label = subagentsLabel([
    agent("b", "waiting", 20, { type: "general-purpose" }),
    agent("x", "completed", 5),
    agent("a", "running", 10),
    agent("f", "failed", 30),
    agent("k", "killed", 40),
    agent("p", "pending", 50),
    agent("i", "idle", 60, { type: "teammate" }),
  ]);
  assert.deepEqual(JSON.parse(label), [
    { description: "Task a", type: "Explore", status: "running" },
    { description: "Task b", type: "general-purpose", status: "waiting" },
    { description: "Task p", type: "Explore", status: "pending" },
    { description: "Task i", type: "teammate", status: "idle" },
  ]);
});

test("subagentsLabel: none going is empty", () => {
  assert.equal(subagentsLabel([]), "");
  assert.equal(subagentsLabel([agent("x", "completed", 1)]), "");
});

test("subagentsLabel: the newest 8, descriptions cut to 80", () => {
  const many = Array.from({ length: 10 }, (_, n) => agent(`n${n}`, "running", 100 - n));
  assert.deepEqual(JSON.parse(subagentsLabel(many)).map((a) => a.description), [7, 6, 5, 4, 3, 2, 1, 0].map((n) => `Task n${n}`));
  const long = JSON.parse(subagentsLabel([agent("l", "running", 1, { description: "d".repeat(100) })]));
  assert.equal(long[0].description, "d".repeat(80));
});

// subagents.ts against a stand-in for Claude Code's mod engine: `handlers` by
// event name, every `hc` call as its arguments, `agents` what $.agent.list()
// answers (change it between calls), `tick()` to run the poll.
function engine({ env = { HC_TERMINAL_ID: "t56" }, hcFails = false } = {}) {
  const handlers = {};
  const hcCalls = [];
  const state = { agents: [], cancelled: false, every: undefined };
  let timer;
  const $ = {
    env: { get: async (name) => env[name] },
    agent: { list: async () => state.agents },
    process: {
      run: async ([program, ...args]) => {
        assert.equal(program, "hc");
        hcCalls.push(args);
        return { exitCode: hcFails ? 1 : 0, stdout: "" };
      },
    },
    clock: { every: (ms, f) => { state.every = ms; timer = f; return { cancel: () => { state.cancelled = true; } }; } },
  };
  register((name, handler) => { handlers[name] = handler; });
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0));
  const fire = async (name, e = {}) => {
    const result = await handlers[name]($, e, async () => ({ passed: name }));
    await settle();
    return result;
  };
  const tick = async () => { timer(); await settle(); };
  return { fire, tick, hcCalls, state };
}

const label = (value) => ["label", "t56", `agent.subagents=${value}`];

test("register: a starting session writes the label once, whatever an earlier one left", async () => {
  const { fire, tick, hcCalls, state } = engine();
  await fire("session.start", { isInteractive: true });
  assert.deepEqual(hcCalls, [label("")]);
  assert.equal(state.every, 2000);
  await tick();
  assert.deepEqual(hcCalls, [label("")], "unchanged: not written again");
});

test("register: a spawn, the poll and a report each write only a change", async () => {
  const { fire, tick, hcCalls, state } = engine();
  await fire("session.start", { isInteractive: true });
  hcCalls.length = 0;
  state.agents = [agent("a", "running", 1)];
  assert.deepEqual(await fire("agent.spawn", { subagentType: "Explore" }), { passed: "agent.spawn" });
  const one = subagentsLabel(state.agents);
  assert.deepEqual(hcCalls, [label(one)]);
  state.agents = [agent("a", "running", 1), agent("b", "waiting", 2)];
  await tick();
  await tick();
  assert.deepEqual(hcCalls, [label(one), label(subagentsLabel(state.agents))]);
  state.agents = [agent("a", "completed", 1), agent("b", "completed", 2)];
  assert.deepEqual(await fire("agent.report", { agentId: "b", status: "completed", text: "" }), { passed: "agent.report" });
  assert.deepEqual(hcCalls.at(-1), label(""));
  assert.equal(hcCalls.length, 3);
});

test("register: a write that failed is tried again", async () => {
  const { fire, tick, hcCalls } = engine({ hcFails: true });
  await fire("session.start", { isInteractive: true });
  await tick();
  assert.deepEqual(hcCalls, [label(""), label("")]);
});

test("register: the session's end empties the label and stops the poll", async () => {
  const { fire, hcCalls, state } = engine();
  await fire("session.start", { isInteractive: true });
  state.agents = [agent("a", "running", 1)];
  await fire("agent.spawn");
  hcCalls.length = 0;
  await fire("session.end", { reason: "prompt_input_exit" });
  assert.deepEqual(hcCalls, [label("")]);
  assert.equal(state.cancelled, true);
});

test("register: an end with the label already empty writes nothing; a /clear keeps the poll", async () => {
  const { fire, hcCalls, state } = engine();
  await fire("session.start", { isInteractive: true });
  hcCalls.length = 0;
  await fire("session.end", { reason: "clear" });
  assert.deepEqual(hcCalls, []);
  assert.equal(state.cancelled, false);
});

test("register: a /resume empties the label and keeps the poll: the process goes on", async () => {
  const { fire, hcCalls, state } = engine();
  await fire("session.start", { isInteractive: true });
  state.agents = [agent("a", "running", 1)];
  await fire("agent.spawn");
  hcCalls.length = 0;
  await fire("session.end", { reason: "resume" });
  assert.deepEqual(hcCalls, [label("")]);
  assert.equal(state.cancelled, false);
});

test("register: outside a herdr-core terminal it calls nothing", async () => {
  for (const [env, isInteractive] of [[{}, true], [{ HC_TERMINAL_ID: "" }, true], [{ HC_TERMINAL_ID: "t56" }, false]]) {
    const { fire, hcCalls, state } = engine({ env });
    await fire("session.start", { isInteractive });
    await fire("agent.spawn");
    await fire("session.end", { reason: "other" });
    assert.deepEqual(hcCalls, []);
    assert.equal(state.every, undefined);
  }
});
