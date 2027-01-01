// Work that goes on after the menu that asked for it has closed. Closing an
// overlay stops what it was doing at its next await, so the status-bar mod,
// which is always drawn, does it instead.

import { run, setShared, shared } from "herdr";

const JOBS = "later.jobs";

/** Has status-bar run job `name` (one of its LATER) with `args`, which are
 *  plain data. Call it before or after closing the overlay. */
export function later(name, ...args) {
  setShared(JOBS, [...(shared(JOBS) ?? []), { name, args }]);
  run("status-bar.later");
}

/** The jobs asked for since the last call, oldest first. For status-bar. */
export function takeJobs() {
  const jobs = shared(JOBS) ?? [];
  if (jobs.length) setShared(JOBS, []);
  return jobs;
}
