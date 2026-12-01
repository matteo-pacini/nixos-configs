// The agent.subagents label's value, apart from the engine so that plain Node
// can test it (tests/js/subagents.test.mjs).

/** How many sub-agents the label holds at most: the newest. */
export const MAX_SUBAGENTS = 8;

/** How long a description may be in the label, in characters. */
export const MAX_DESCRIPTION = 80;

const ENDED = new Set(["completed", "failed", "killed"]);

/** The agent.subagents label for `$.agent.list()`'s `agents`: a JSON array of
 *  the ones still going, oldest first, as `{ description, type, status }`;
 *  "" when none is. */
export function subagentsLabel(agents) {
  const going = agents
    .filter((agent) => !ENDED.has(agent.status))
    .sort((a, b) => a.startTime - b.startTime)
    .slice(-MAX_SUBAGENTS)
    .map(({ description, type, status }) => ({ description: description.slice(0, MAX_DESCRIPTION), type, status }));
  return going.length ? JSON.stringify(going) : "";
}
