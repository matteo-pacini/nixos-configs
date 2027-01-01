// Stand-in for herdr-app's "herdr" module. Every call goes to a handler a
// test installs with `mock({ exec: (cmd, args, opts) => ... })`; one that
// isn't installed throws, so a test can't silently depend on it. `calls`
// records each call as [name, ...args].

export const calls = [];
let handlers = {};

/** Replaces the handlers and clears `calls`. */
export function mock(next) {
  handlers = next;
  calls.length = 0;
}

const stub = (name) => (...args) => {
  calls.push([name, ...args]);
  if (!handlers[name]) throw new Error(`herdr stub: ${name}() has no handler in this test`);
  return handlers[name](...args);
};

export const exec = stub("exec");
export const hc = stub("hc");
export const notify = stub("notify");
export const readTextFile = stub("readTextFile");
export const appHome = stub("appHome");
export const focused = stub("focused");
export const layout = stub("layout");
export const panes = stub("panes");
export const spaces = stub("spaces");
export const window = stub("window");
export const machines = stub("machines");
export const run = stub("run");
export const openOverlay = stub("openOverlay");
export const theme = stub("theme");
export const shared = stub("shared");
export const setShared = stub("setShared");
export const settings = stub("settings");
export const watchFolder = stub("watchFolder");
export const agents = stub("agents");
export const terminals = stub("terminals");
export const setAgentOrder = stub("setAgentOrder");
export const closeOverlay = stub("closeOverlay");
export const props = stub("props");
export const home = stub("home");
export const keys = stub("keys");
export const knownAgents = stub("knownAgents");
export const pickFolder = stub("pickFolder");
export const nextCommand = stub("nextCommand");
