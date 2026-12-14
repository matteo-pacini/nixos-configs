// CPU and memory per machine, as the space-tree mod's machine headings show
// them: the line `herdr-metrics` prints (scripts/metrics.sh, installed on
// every herdr-core host), what a run of it does to a machine's record, and
// the words and levels drawn from that record. No herdr calls, so Node tests
// can load it.

/** How often a machine is sampled, and how long one run may take (ms). The
 *  timeout stays under the interval, so runs never pile up. */
export const INTERVAL = 5000;
export const TIMEOUT = 3000;
/** A sample this old (ms) is stale, drawn dim; one older is gone, and the
 *  heading says its connection instead. */
export const FRESH = 12000;
export const GONE = 30000;
/** After this many failed runs in a row, a machine is tried only every RETRY
 *  ms: a host not rebuilt yet has no sampler, and gains one without
 *  reconnecting. */
export const FAILS = 3;
export const RETRY = 60000;

const FIELDS = ["total", "idle", "ncpu", "memTotal", "memUsed", "swapTotal", "swapUsed", "load1", "pressure"];

/** One `herdr-metrics` line as { total, idle, ncpu, memTotal, memUsed,
 *  swapTotal, swapUsed, load1, pressure } (bytes; `pressure` 0 where the OS
 *  reports none). Throws "parse error" for anything but nine numbers. */
export function parse(stdout) {
  const words = stdout.trim().split(/\s+/);
  const nums = words.map(Number);
  if (words.length !== FIELDS.length || nums.some((n) => !Number.isFinite(n)) || nums[2] < 1 || nums[3] <= 0) throw new Error("parse error");
  return Object.fromEntries(FIELDS.map((f, i) => [f, nums[i]]));
}

/** The CPU % between baseline `base` ({ total, idle, at }) and sample `s`
 *  taken at `now`: { cpu, base } with the baseline for the next sample. `cpu`
 *  is null when there is no usable baseline: none yet, older than GONE, or
 *  counters that went backwards (a reboot, a wrap). */
export function next(base, s, now) {
  const dt = base ? s.total - base.total : 0;
  const di = base ? s.idle - base.idle : 0;
  const ok = base && now - base.at <= GONE && dt > 0 && di >= 0 && di <= dt;
  return { cpu: ok ? (100 * (dt - di)) / dt : null, base: { total: s.total, idle: s.idle, at: now } };
}

/** A machine's record before its first run. `id`: hc's id for the machine
 *  (undefined for this computer); a record for another id is dropped. */
export const fresh = (id) => ({ id, base: null, sample: null, cpus: [], at: 0, fails: 0, tried: 0, reason: null, busy: false });

/** Record `r` after a run at `now` that printed `stdout` with exit 0. A line
 *  that doesn't parse counts as a failure. */
export function record(r, stdout, now) {
  let s;
  try {
    s = parse(stdout);
  } catch (e) {
    return failed(r, e.message, now);
  }
  const { cpu, base } = next(r.base, s, now);
  return { ...r, base, sample: s, cpus: cpu === null ? [] : [...r.cpus, cpu].slice(-2), at: now, fails: 0, tried: now, reason: null };
}

/** Record `r` after a run at `now` that failed for `reason`. */
export const failed = (r, reason, now) => ({ ...r, fails: r.fails + 1, tried: now, reason });

/** Whether record `r` (or none yet) should be sampled at `now`. */
export const due = (r, now) => !r || (!r.busy && (r.fails < FAILS || now - r.tried >= RETRY));

/** How old record `r`'s sample is at `now`: "none", "fresh", "stale" or "gone". */
export function age(r, now) {
  if (!r?.sample) return "none";
  const ms = now - r.at;
  return ms <= FRESH ? "fresh" : ms <= GONE ? "stale" : "gone";
}

/** Record `r`'s figures: { cpu (the latest %, null until two samples), cpuMean
 *  (of the last two, what the CPU level goes by), ram (%), pressure }. */
export function figures(r) {
  const s = r.sample;
  const cpu = r.cpus.at(-1) ?? null;
  const cpuMean = r.cpus.length ? r.cpus.reduce((a, b) => a + b, 0) / r.cpus.length : null;
  return { cpu, cpuMean, ram: (100 * s.memUsed) / s.memTotal, pressure: s.pressure };
}

/** "normal", "caution" or "critical" for a CPU % (`kind` "cpu") or a RAM %
 *  (`kind` "ram"). RAM goes by `pressure` where the OS reports one (macOS:
 *  1, 2 warn, 4 critical): macOS fills RAM on purpose, so its used % says
 *  little about trouble. */
export function level(kind, pct, pressure = 0) {
  if (kind === "ram" && pressure > 0) return pressure >= 4 ? "critical" : pressure >= 2 ? "caution" : "normal";
  const [caution, critical] = kind === "cpu" ? [80, 95] : [80, 92];
  return pct >= critical ? "critical" : pct >= caution ? "caution" : "normal";
}

/** A percentage as the meter prints it: whole, at most 100%, "—" for none. */
export const percent = (pct) => (pct === null ? "—" : `${Math.round(Math.min(Math.max(pct, 0), 100))}%`);

const gib = (bytes) => (bytes / 2 ** 30).toFixed(1);
const PRESSURE = { 1: "normal", 2: "warn", 4: "critical" };
const word = (lvl) => (lvl === "normal" ? "" : " — high");
const two = (n) => String(n).padStart(2, "0");

/** When a machine went away (`since`, epoch ms), as "since 14:03" within a
 *  day of `now`, else "for 3d". */
export function since(ms, now) {
  if (!ms) return "";
  if (now - ms >= 86400000) return ` for ${Math.floor((now - ms) / 86400000)}d`;
  const d = new Date(ms);
  return ` since ${two(d.getHours())}:${two(d.getMinutes())}`;
}

/** The status tooltip of a machine heading, one fact a line: `label` and
 *  `status` (its connection, as the heading would say it), record `r` (or
 *  none), hc's `machine` entry (null for this computer) and `version` (hc's,
 *  null when unknown). */
export function tooltip({ label, status, r, machine, version, now }) {
  const head = `${label} · ${status}${machine && machine.state !== "connected" ? since(machine.since_ms, now) : ""}`;
  const tail = version ? [`hc ${version}`] : [];
  if (machine && machine.state !== "connected") return [head, machine.why, ...tail].filter(Boolean).join("\n");
  const when = age(r, now);
  if (when === "none" || when === "gone") {
    const why = r?.reason ? [`Metrics unavailable: ${r.reason}`] : [];
    return [head, ...why, ...tail].join("\n");
  }
  const s = r.sample;
  const { cpu, cpuMean, ram, pressure } = figures(r);
  const cores = `${s.ncpu} core${s.ncpu === 1 ? "" : "s"}`;
  const cpuLine = cpu === null
    ? `CPU — (next sample in ${INTERVAL / 1000} s) · ${cores} · load ${s.load1}`
    : `CPU ${percent(cpu)} of ${cores} · load ${s.load1}${word(level("cpu", cpuMean))}`;
  const ramLine = `RAM ${gib(s.memUsed)} / ${gib(s.memTotal)} GiB (${percent(ram)})${pressure ? ` · pressure ${PRESSURE[pressure] ?? pressure}` : ""}${word(level("ram", ram, pressure))}`;
  const swapLine = s.swapTotal ? `Swap ${gib(s.swapUsed)} / ${gib(s.swapTotal)} GiB` : "No swap";
  // A clock time, not an age: the text is fixed when the heading is drawn,
  // which may be long before the tooltip shows.
  const at = new Date(r.at);
  const stamp = `sampled at ${two(at.getHours())}:${two(at.getMinutes())}:${two(at.getSeconds())}${when === "stale" ? " (stale)" : ""}`;
  return [head, cpuLine, ramLine, swapLine, [...tail, stamp].join(" · ")].join("\n");
}

/** Whether record `r` has a fresh sample at `now` with CPU or RAM critical. */
export function critical(r, now) {
  if (age(r, now) !== "fresh") return false;
  const f = figures(r);
  return level("cpu", f.cpuMean ?? 0) === "critical" || level("ram", f.ram, f.pressure) === "critical";
}

/** What a heading draws from record `r` at `now`, as one string: a run that
 *  leaves it the same needs no redraw. */
export function face(r, now) {
  const when = age(r, now);
  if (when === "none" || when === "gone") return `${when} ${r?.reason ?? ""}`;
  const f = figures(r);
  return [when, percent(f.cpu), percent(f.ram), level("cpu", f.cpuMean ?? 0), level("ram", f.ram, f.pressure)].join(" ");
}

/** The records of `metrics` (by machine name, "local" for this computer)
 *  still to keep once hc lists `list`: this computer's, and those of machines
 *  still connected under the same id. A machine that went away or came back
 *  as another starts over. */
export const keep = (metrics, list) =>
  Object.fromEntries(Object.entries(metrics).filter(([k, r]) => k === "local" || list.some((m) => m.name === k && m.state === "connected" && m.id === r.id)));
