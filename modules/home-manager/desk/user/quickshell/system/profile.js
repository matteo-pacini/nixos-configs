// What the system panel reads on this host, from its description: host.json's
// `system` object (custom.desk.system, README.md "System panel"). Discovery's
// command, what its output resolves to, the list of files to read, the
// sections, the bar item's temperatures and the hover list. No QML here, so the
// same file runs under node for the tests.

const GPU_SECTION = {
    "amdgpu-dgpu": "egpu",
    "amdgpu-apu": "igpu",
    "aurora": "gpu"
};

function has(desc, kind) {
    return (desc?.gpus ?? []).some(g => g.kind === kind);
}

function gpuOf(desc, kind) {
    return (desc?.gpus ?? []).find(g => g.kind === kind) ?? null;
}

function amd(desc) {
    return has(desc, "amdgpu-dgpu") || has(desc, "amdgpu-apu");
}

function clusters(desc) {
    return desc?.cpu?.clusters ?? [];
}

function temperature(desc, id) {
    return (desc?.temperatures ?? []).find(t => t.id === id) ?? null;
}

// Whether any channel is matched by its label, so discovery lists labels.
function wantsLabels(desc) {
    const sources = [...(desc?.temperatures ?? []).map(t => t.source), ...(desc?.fans ?? []), ...(desc?.power ?? []).map(p => p.source)];
    return sources.some(s => s && (s.label || s.labelPrefix));
}

// Discovery, one shell script. A line only runs for hardware the
// description has: the amdgpu and connector lines for an amdgpu GPU, the
// per-CPU clocks without clusters, the hwmon labels when a channel is
// matched by label (label files are fixed strings, not sensor reads).
function command(desc) {
    return ["sh", "-c", [
            "for h in /sys/class/hwmon/hwmon*; do printf 'hwmon %s %s %s\\n' \"$h\" \"$(cat \"$h/name\")\" \"$(readlink -f \"$h/device\")\"; done",
            // Byte 2 of gpu_metrics is its format: 2 is the APU layout.
            amd(desc) ? "for g in /sys/bus/pci/drivers/amdgpu/*:*; do printf 'gpu %s %s\\n' \"$(readlink -f \"$g\")\" \"$(od -An -tu1 -j2 -N1 \"$g/gpu_metrics\" 2>/dev/null | tr -d ' ')\"; done" : "",
            amd(desc) ? "for c in /sys/class/drm/card*-*; do printf 'conn %s\\n' \"$(readlink -f \"$c\")\"; done" : "",
            desc?.storage?.hwmon || desc?.storage?.block ? "for b in /sys/block/nvme*; do printf 'block %s\\n' \"$(readlink -f \"$b\")\"; done" : "",
            clusters(desc).length ? "" : "for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq; do printf 'freq %s\\n' \"$f\"; done",
            wantsLabels(desc) ? "for l in /sys/class/hwmon/hwmon*/*_label; do printf 'label %s %s\\n' \"$l\" \"$(cat \"$l\")\"; done" : ""
        ].filter(l => l !== "").join("\n")];
}

// The input files of `source` ({ hwmon, input | label | labelPrefix }) among
// the channels of `type` (temp, fan, power), in channel order. The hwmon is
// the first of that name by device path.
function resolve(source, type, hw, labels) {
    if (!source)
        return [];
    const h = hw.filter(x => x.name === source.hwmon).sort((a, b) => a.dev.localeCompare(b.dev))[0];
    if (!h)
        return [];
    if (source.input)
        return [`${h.dir}/${source.input}_input`];
    const re = new RegExp(`^${type}(\\d+)_label$`);
    return labels.filter(l => l.dir === h.dir && re.test(l.name) && (source.label ? l.text === source.label : !!source.labelPrefix && l.text.startsWith(source.labelPrefix))).sort((a, b) => Number(a.name.match(re)[1]) - Number(b.name.match(re)[1])).map(l => `${h.dir}/${l.name.replace(/_label$/, "_input")}`);
}

// Where everything is, from discovery's output: hwmon directories resolved
// by name and device, the GPUs and their PCI path, connectors, the NVMe
// block device, and each described channel's files.
function parseTopo(text, desc) {
    const hw = [];
    const gpus = [];
    const conns = [];
    const blocks = [];
    const freqs = [];
    const labels = [];
    for (const line of text.split("\n")) {
        const f = line.split(" ");
        if (f[0] === "hwmon" && f.length >= 4)
            hw.push({
                dir: f[1],
                name: f[2],
                dev: f[3]
            });
        else if (f[0] === "gpu" && f[1])
            gpus.push({
                path: f[1],
                format: f[2] ?? ""
            });
        else if (f[0] === "conn" && f[1] && !/Writeback/.test(f[1]))
            conns.push(f[1]);
        else if (f[0] === "block" && f[1])
            blocks.push(f[1]);
        else if (f[0] === "freq" && f[1] && !f[1].includes("*"))
            freqs.push(f[1]);
        else if (f[0] === "label" && f[1] && !f[1].includes("*"))
            labels.push({
                dir: f[1].replace(/\/[^/]+$/, ""),
                name: f[1].split("/").pop(),
                text: f.slice(2).join(" ")
            });
    }
    freqs.sort((a, b) => Number(a.match(/cpu(\d+)/)[1]) - Number(b.match(/cpu(\d+)/)[1]));
    const named = name => hw.filter(h => h.name === name).sort((a, b) => a.dev.localeCompare(b.dev));
    const gpu = g => {
        if (!g)
            return null;
        const m = g.path.match(/^(\/sys\/devices\/pci[0-9a-f:]+)\/(.+)$/);
        const chain = m ? m[2].split("/") : [];
        const hop = chain.length >= 2 ? {
            port: m[1] + "/" + chain[0],
            device: m[1] + "/" + chain[0] + "/" + chain[1]
        } : null;
        return {
            path: g.path,
            address: g.path.split("/").pop(),
            hwmon: hw.find(h => h.name === "amdgpu" && h.dev === g.path)?.dir ?? "",
            hop,
            connectors: conns.filter(c => c.startsWith(g.path + "/drm/")).map(c => ({
                        dir: c,
                        name: c.split("/").pop().replace(/^card\d+-/, "")
                    })).sort((a, b) => a.name.localeCompare(b.name, undefined, {
                        numeric: true
                    }))
        };
    };
    const storage = desc?.storage ?? {};
    const nvme = storage.hwmon ? named(storage.hwmon)[0] ?? null : null;
    const block = storage.block ? blocks.find(b => b.endsWith("/" + storage.block)) ?? "" : nvme ? blocks.find(b => b.startsWith(nvme.dev + "/")) ?? "" : "";
    const temps = {};
    for (const t of desc?.temperatures ?? [])
        temps[t.id] = resolve(t.source, "temp", hw, labels);
    return {
        temps,
        dimms: desc?.memory?.moduleSensor ? named(desc.memory.moduleSensor).map(h => h.dir) : [],
        nvme: nvme?.dir ?? "",
        block,
        igpu: has(desc, "amdgpu-apu") ? gpu(gpus.find(g => g.format === "2")) : null,
        egpu: has(desc, "amdgpu-dgpu") ? gpu(gpus.find(g => g.format !== "2")) : null,
        freqs,
        fans: (desc?.fans ?? []).map(s => resolve(s, "fan", hw, labels)[0] ?? ""),
        power: (desc?.power ?? []).map(p => resolve(p.source, "power", hw, labels)[0] ?? "")
    };
}

// The files to read: { key, file, min (lowest level), max, rate, bin,
// egpu (only while it is awake) }. rate: "fast" every second (every 5 s
// at level 0), "slow" every 10 s, "once" when the panel opens. Levels are
// Sensors.qml's: 0 closed, 1 hover list, 2 panel open.
function sources(topo, desc, lockedPath) {
    const t = topo;
    if (!t)
        return [];
    const out = [];
    const add = (key, file, min, rate, extra) => {
        if (file)
            out.push(Object.assign({
                key,
                file,
                min,
                max: 2,
                rate,
                bin: false,
                egpu: false
            }, extra ?? {}));
    };
    const e = t.egpu;
    const i = t.igpu;
    const bar = desc?.bar ?? [];
    // A temperature the bar item shows is read while closed; the others
    // from the hover list on.
    for (const temp of desc?.temperatures ?? [])
        (t.temps[temp.id] ?? []).forEach((f, n) => add(`temp_${temp.id}_${n}`, f, bar.includes(temp.id) ? 0 : 1, "fast"));
    if (e) {
        // Junction, the temperature the card limits itself by.
        add("egpuJuncHw", e.hwmon && e.hwmon + "/temp2_input", 0, "fast", {
            max: 0,
            egpu: true
        });
        add("egpuStatus", e.path + "/power/runtime_status", 0, "fast", {
            max: 2
        });
        for (const n of [1, 2, 3])
            add("egpuCrit" + n, e.hwmon && `${e.hwmon}/temp${n}_crit`, 0, "once", {
                egpu: true
            });
        add("egpuMetrics", e.path + "/gpu_metrics", 1, "fast", {
            bin: true,
            egpu: true
        });
        add("egpuVram", e.path + "/mem_info_vram_used", 2, "fast", {
            egpu: true
        });
        add("egpuVramTotal", e.path + "/mem_info_vram_total", 2, "once");
        add("egpuPwm", e.hwmon && e.hwmon + "/pwm1", 2, "fast", {
            egpu: true
        });
        add("egpuPwmEnable", e.hwmon && e.hwmon + "/pwm1_enable", 2, "once", {
            egpu: true
        });
        add("egpuCap", e.hwmon && e.hwmon + "/power1_cap", 2, "once", {
            egpu: true
        });
        add("egpuDevice", e.path + "/device", 2, "once");
        add("egpuRevision", e.path + "/revision", 2, "once");
        add("egpuDpmPcie", e.path + "/pp_dpm_pcie", 2, "slow", {
            egpu: true
        });
        if (e.hop) {
            add("linkSpeed", e.hop.device + "/current_link_speed", 2, "slow");
            add("linkWidth", e.hop.device + "/current_link_width", 2, "slow");
            add("linkMaxSpeed", e.hop.port + "/max_link_speed", 2, "once");
            add("linkMaxWidth", e.hop.port + "/max_link_width", 2, "once");
            for (const a of ["correctable", "nonfatal", "fatal"])
                add("aerHop_" + a, `${e.hop.device}/aer_dev_${a}`, 2, "once");
        }
        for (const a of ["correctable", "nonfatal", "fatal"])
            add("aerGpu_" + a, `${e.path}/aer_dev_${a}`, 2, "once");
        e.connectors.forEach((c, n) => {
            add("econn" + n, c.dir + "/status", 2, "slow");
            add("econnOn" + n, c.dir + "/enabled", 2, "slow");
        });
    }
    if (i) {
        add("igpuMetrics", i.path + "/gpu_metrics", 1, "fast", {
            bin: true
        });
        add("igpuBusy", i.path + "/gpu_busy_percent", 2, "fast");
        add("igpuVram", i.path + "/mem_info_vram_used", 2, "fast");
        add("igpuVramTotal", i.path + "/mem_info_vram_total", 2, "once");
        add("igpuPower", i.hwmon && i.hwmon + "/power1_average", 2, "fast");
        add("igpuFreq", i.hwmon && i.hwmon + "/freq1_input", 2, "fast");
        add("igpuVolt", i.hwmon && i.hwmon + "/in0_input", 2, "fast");
        add("igpuVoltNb", i.hwmon && i.hwmon + "/in1_input", 2, "fast");
        i.connectors.forEach((c, n) => {
            add("iconn" + n, c.dir + "/status", 2, "slow");
            add("iconnOn" + n, c.dir + "/enabled", 2, "slow");
        });
    }
    t.dimms.forEach((d, n) => {
        add("dimm" + n, d + "/temp1_input", 1, "slow");
        add("dimmMax" + n, d + "/temp1_max", 1, "once");
        add("dimmCrit" + n, d + "/temp1_crit", 1, "once");
    });
    if (t.nvme) {
        add("nvmeTemp", t.nvme + "/temp1_input", 1, "slow");
        add("nvmeMax", t.nvme + "/temp1_max", 1, "once");
    }
    if (t.block) {
        add("block", t.block + "/stat", 2, "fast");
        add("blockSize", t.block + "/size", 2, "once");
    }
    t.freqs.forEach((f, n) => add("freq" + n, f, 2, "fast"));
    // A cluster's CPUs share one clock, so its policy has the figures.
    clusters(desc).forEach((c, n) => {
        const dir = `/sys/devices/system/cpu/cpufreq/policy${c.policy}/`;
        add("clusterFreq" + n, dir + "scaling_cur_freq", 2, "fast");
        add("clusterMax" + n, dir + "cpuinfo_max_freq", 2, "once");
        add("clusterScaling" + n, dir + "scaling_max_freq", 2, "once");
        add("clusterGovernor" + n, dir + "scaling_governor", 2, "once");
    });
    if (clusters(desc).length === 0) {
        const cpu0 = "/sys/devices/system/cpu/cpu0/cpufreq/";
        add("cpuinfoMax", cpu0 + "cpuinfo_max_freq", 2, "once");
        add("scalingMax", cpu0 + "scaling_max_freq", 2, "once");
        add("governor", cpu0 + "scaling_governor", 2, "once");
        add("epp", cpu0 + "energy_performance_preference", 2, "once");
    }
    const aurora = gpuOf(desc, "aurora");
    if (aurora && aurora.path) {
        add("agxStats", aurora.path + "/agx_stats", 2, "fast");
        add("agxMemory", aurora.path + "/gpu_memory", 2, "fast");
    }
    (t.fans ?? []).forEach((f, n) => add("fan" + n, f, 2, "fast"));
    (t.power ?? []).forEach((f, n) => add("power" + n, f, 2, "fast"));
    if (desc?.ac)
        add("ac", `/sys/class/power_supply/${desc.ac}/online`, 2, "slow");
    add("cpuinfo", "/proc/cpuinfo", 2, "once");
    add("procStat", "/proc/stat", 2, "fast");
    add("meminfo", "/proc/meminfo", 2, "fast");
    add("loadavg", "/proc/loadavg", 2, "fast");
    add("netdev", "/proc/net/dev", 2, "fast");
    add("route", "/proc/net/route", 2, "once");
    add("locked", lockedPath, 2, "once");
    if (has(desc, "amdgpu-dgpu"))
        add("lact", "/etc/lact/config.yaml", 2, "once");
    return out;
}

// The panel's sections in order: CPU, memory, one per GPU as described,
// storage and network.
function sections(desc) {
    return ["cpu", "mem", ...(desc?.gpus ?? []).map(g => GPU_SECTION[g.kind]).filter(x => x), "storage"];
}

// The largest of the readings that were read, or null for none.
function highest(values) {
    const read = values.filter(x => x !== null && x !== undefined);
    return read.length ? Math.max(...read) : null;
}

// agx_stats and gpu_memory: "key value" lines, numbers by key.
function keyValues(text) {
    const out = {};
    for (const line of String(text ?? "").split("\n")) {
        const m = line.trim().match(/^(\w+)\s+(-?\d+)$/);
        if (m)
            out[m[1]] = Number(m[2]);
    }
    return out;
}

// The Apple GPU's figures from agx_stats and gpu_memory texts, each null when
// its file or key is missing. util1..4 and temperature_raw are left out: their
// encoding is not known.
function aurora(stats, memory) {
    const a = stats ? keyValues(stats) : {};
    const m = memory ? keyValues(memory) : {};
    const n = x => x === undefined ? null : x;
    return {
        busyNs: n(a.busy_ns),
        clockMHz: a.requested_frequency_hz === undefined ? null : a.requested_frequency_hz / 1e6,
        powerW: a.power_mw === undefined ? null : a.power_mw / 1000,
        resident: m.user_resident === undefined || m.kernel_resident === undefined ? null : m.user_resident + m.kernel_resident,
        committed: n(m.user_committed),
        limit: n(m.limit),
        clientLimit: n(m.client_limit)
    };
}

// "0 · 1520 rpm", a missing fan as "–"; "–" with none read.
function rpmText(rpms) {
    if (!rpms.length || rpms.every(x => x === null))
        return "–";
    return rpms.map(x => x === null ? "–" : String(Math.round(x))).join(" · ") + " rpm";
}

// GPU load in percent from two busy_ns readings and the time between them
// (ms), or null without both.
function gpuLoad(busyBefore, busyAfter, ms) {
    if (busyBefore === null || busyBefore === undefined || busyAfter === null || busyAfter === undefined || !(ms > 0))
        return null;
    return Math.max(0, Math.min(100, (busyAfter - busyBefore) / (ms * 1e6) * 100));
}

function degrees(x) {
    return x === null || x === undefined ? "–" : `${Math.round(x)} °C`;
}

// The hover list's rows, [label, text, heat], in the description's order.
// `heat(kind, t)` is Sensors.heat. Named rows (not a temperature's id):
// "cores" the APU's hottest core, "egpu" the eGPU's three or its state,
// "igpu", "modules" the memory modules, "nvme".
function hoverRows(desc, s, heat) {
    const rows = [];
    for (const id of desc?.hover ?? []) {
        const temp = temperature(desc, id);
        if (temp) {
            const x = s.temps?.[id] ?? null;
            rows.push([temp.label, degrees(x), heat(id, x)]);
        } else if (id === "cores") {
            rows.push(["hottest core", degrees(s.cpuHottest), heat("core", s.cpuHottest)]);
        } else if (id === "egpu") {
            if (s.egpuPresent && s.egpuAwake)
                rows.push(["eGPU edge", degrees(s.egpuEdge), heat("edge", s.egpuEdge)], ["eGPU junction", degrees(s.egpuJunction), heat("junction", s.egpuJunction)], ["eGPU memory", degrees(s.egpuMem), heat("mem", s.egpuMem)]);
            else
                rows.push(["eGPU", s.egpuPresent ? "asleep" : "not connected", 0]);
        } else if (id === "igpu") {
            rows.push(["iGPU", degrees(s.igpuTemp), heat("igpu", s.igpuTemp)]);
        } else if (id === "modules") {
            const dimms = s.dimms ?? [];
            rows.push(["memory modules", dimms.length ? dimms.map(x => Math.round(x)).join(" · ") + " °C" : "–", heat("dimm", dimms.length ? Math.max(...dimms) : null)]);
        } else if (id === "nvme") {
            rows.push(["NVMe", degrees(s.nvmeTemp), heat("nvme", s.nvmeTemp)]);
        }
    }
    return rows;
}

// The CPU section's thread bars from `loads`, each thread's load in percent
// by CPU number (a missing one is 0): { grouped, groups: [{ label, kind,
// bars: [{ cpu, kind, load, role, tip }] }], legend: [[text, role]] }.
// A bar's role is "busy" above 80 %, else its cluster's kind ("efficiency",
// "performance"), else "plain".
// No cluster with a kind (one core type): one unlabelled group of every
// thread in CPU order, no hover text, no legend. With one: a group per
// cluster in the description's order, labelled with its name, then the CPUs
// no cluster names, unlabelled; the legend counts each kind's CPUs, then busy.
function threadBars(desc, loads) {
    const bar = (cpu, kind, grouped) => {
        const load = loads[cpu] ?? 0;
        return {
            cpu,
            kind,
            load,
            role: load > 80 ? "busy" : kind ?? "plain",
            tip: grouped ? [`cpu${cpu}`, kind, `${Math.round(load)} %`].filter(x => x).join(" · ") : ""
        };
    };
    const described = clusters(desc);
    if (!described.some(c => c.kind))
        return {
            grouped: false,
            groups: [{ label: "", kind: null, bars: Array.from(loads, (l, cpu) => bar(cpu, null, false)) }],
            legend: []
        };
    const named = new Set([].concat(...described.map(c => c.cpus)));
    const rest = Array.from(loads, (l, cpu) => cpu).filter(cpu => !named.has(cpu));
    const groups = [...described.map(c => ({ label: c.name, kind: c.kind ?? null, cpus: c.cpus })), { label: "", kind: null, cpus: rest }]
        .map(g => ({ label: g.label, kind: g.kind, bars: g.cpus.filter(cpu => cpu < loads.length).map(cpu => bar(cpu, g.kind, true)) }))
        .filter(g => g.bars.length);
    if (!groups.length)
        return { grouped: true, groups, legend: [] };
    const legend = ["efficiency", "performance"].map(kind => [kind, described.filter(c => c.kind === kind).reduce((n, c) => n + c.cpus.length, 0)])
        .filter(([, n]) => n)
        .map(([kind, n]) => [`${kind} ×${n}`, kind]);
    return { grouped: true, groups, legend: [...legend, ["busy > 80 %", "busy"]] };
}

// The bar item's temperatures, [value, heat], each one read: a temperature's
// id, or "egpu-junction" while the eGPU is there and awake. Each must be one
// Sensors reads while closed (level 0 sources).
function chip(desc, s, heat) {
    return (desc?.bar ?? []).map(id => {
        if (id === "egpu-junction")
            return [s.egpuPresent && s.egpuAwake ? s.egpuJunction : null, heat("junction", s.egpuJunction)];
        const x = s.temps?.[id] ?? null;
        return [x, heat(id, x)];
    }).filter(t => t[0] !== null && t[0] !== undefined);
}

if (typeof module !== "undefined")
    module.exports = {
        has,
        gpuOf,
        clusters,
        temperature,
        command,
        parseTopo,
        sources,
        sections,
        highest,
        keyValues,
        aurora,
        rpmText,
        gpuLoad,
        degrees,
        hoverRows,
        threadBars,
        chip
    };
