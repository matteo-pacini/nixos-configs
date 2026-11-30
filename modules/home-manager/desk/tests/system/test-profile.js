// The system panel's description library (quickshell/system/profile.js):
// BrightFalls' frozen description must give the discovery script and the
// reads recorded from the panel before it took a description
// (fixtures/brightfalls.reads.json); NightSprings-NixOS' description against
// invented discovery output and GPU files in the real formats.
// Run: node test-profile.js <directory holding profile.js> <tests/host-files>
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const P = require(path.join(path.resolve(process.argv[2]), "profile.js"));
const hostFiles = path.resolve(process.argv[3]);
const fixture = name => fs.readFileSync(path.join(__dirname, "fixtures", name), "utf8");
const desc = host => JSON.parse(fs.readFileSync(path.join(hostFiles, host, "host.json"), "utf8")).system;
let n = 0;
const t = (name, f) => {
    try {
        f();
    } catch (e) {
        console.error(`not ok: ${name}`);
        throw e;
    }
    n++;
};

// ---- BrightFalls: what it read before, exactly --------------------------
const bf = desc("brightfalls");
const recorded = JSON.parse(fixture("brightfalls.reads.json"));
const bfText = fixture("brightfalls.discovery");
// The eGPU's PCI subtree removed: the card unplugged.
const bfNoCard = bfText.split("\n").filter(l => !/0000:02:00.0\/0000:03:00.0/.test(l)).join("\n");
// The only key that changed name: the CPU temperature is a described one now.
const renamed = list => list.map(s => s.key === "temp_cpu_0" ? { ...s, key: "cpuTemp" } : s);

t("BrightFalls: the discovery script as recorded", () => {
    const c = P.command(bf);
    assert.deepEqual(c.slice(0, 2), ["sh", "-c"]);
    assert.equal(c[2], recorded.script);
});

t("BrightFalls: every read, its level, rate and gate as recorded, with the eGPU", () => {
    assert.deepEqual(renamed(P.sources(P.parseTopo(bfText, bf), bf, "@locked@")), recorded.egpu);
});

t("BrightFalls: every read as recorded, the eGPU unplugged", () => {
    assert.deepEqual(renamed(P.sources(P.parseTopo(bfNoCard, bf), bf, "@locked@")), recorded.noEgpu);
});

t("BrightFalls: df's mounts as recorded", () => {
    assert.deepEqual(bf.storage.mounts, recorded.df);
});

t("BrightFalls: the sections in today's order", () => {
    assert.deepEqual(P.sections(bf), ["cpu", "mem", "egpu", "igpu", "storage"]);
});

// heat() as Sensors.qml has it, for BrightFalls' kinds, with its fixed and
// kernel-derived limits at their fallbacks.
const bfHeat = (kind, x) => {
    if (x === null || x === undefined)
        return 0;
    const lim = { cpu: [75, 92], core: [85, 95], edge: [80, 90], junction: [90, 100], mem: [80, 90], igpu: [80, 95], dimm: [55, 75], nvme: [70, 80] }[kind];
    return lim ? (x >= lim[1] ? 2 : x >= lim[0] ? 1 : 0) : 0;
};
const awake = {
    temps: { cpu: 76.4 }, cpuHottest: 70.2, egpuPresent: true, egpuAwake: true,
    egpuEdge: 51, egpuJunction: 93, egpuMem: 70, igpuTemp: 48.6, dimms: [41.5, 43], nvmeTemp: 39
};

t("BrightFalls: the hover list's rows and texts, the eGPU awake", () => {
    assert.deepEqual(P.hoverRows(bf, awake, bfHeat), [
        ["CPU", "76 °C", 1], ["hottest core", "70 °C", 0],
        ["eGPU edge", "51 °C", 0], ["eGPU junction", "93 °C", 1], ["eGPU memory", "70 °C", 0],
        ["iGPU", "49 °C", 0], ["memory modules", "42 · 43 °C", 0], ["NVMe", "39 °C", 0]
    ]);
});

t("BrightFalls: the hover list, the eGPU asleep, then absent, nothing else read", () => {
    const s = { egpuPresent: true, egpuAwake: false, dimms: [] };
    assert.deepEqual(P.hoverRows(bf, s, bfHeat), [
        ["CPU", "–", 0], ["hottest core", "–", 0], ["eGPU", "asleep", 0],
        ["iGPU", "–", 0], ["memory modules", "–", 0], ["NVMe", "–", 0]
    ]);
    assert.deepEqual(P.hoverRows(bf, { ...s, egpuPresent: false }, bfHeat)[2], ["eGPU", "not connected", 0]);
});

t("BrightFalls: the bar's temperatures, CPU then the junction while awake", () => {
    assert.deepEqual(P.chip(bf, awake, bfHeat), [[76.4, 1], [93, 1]]);
    assert.deepEqual(P.chip(bf, { ...awake, egpuAwake: false }, bfHeat), [[76.4, 1]]);
    assert.deepEqual(P.chip(bf, { egpuPresent: false }, bfHeat), []);
});

// ---- NightSprings-NixOS -------------------------------------------------
const ns = desc("nightsprings-nixos");
const nsTopo = P.parseTopo(fixture("nightsprings.discovery"), ns);
const nsReads = P.sources(nsTopo, ns, "@locked@");
const H = "/sys/class/hwmon/hwmon2/";

t("NightSprings: discovery lists hwmon, blocks and labels, nothing of amdgpu or per-CPU clocks", () => {
    const script = P.command(ns)[2];
    assert.match(script, /\/sys\/class\/hwmon\/hwmon\*; do printf 'hwmon/);
    assert.match(script, /\/sys\/block\/nvme\*/);
    assert.match(script, /\*_label; do printf 'label/);
    assert.doesNotMatch(script, /amdgpu|drm|scaling_cur_freq/);
});

t("NightSprings: SoC Die Temperature by its exact label", () => {
    assert.deepEqual(nsTopo.temps.soc, [H + "temp9_input"]);
});

t("NightSprings: a cluster is every channel its label prefix names, in channel order", () => {
    assert.deepEqual(nsTopo.temps["e-cluster"], [H + "temp10_input", H + "temp11_input", H + "temp12_input"]);
    assert.deepEqual(nsTopo.temps["p0-cluster"], [H + "temp13_input", H + "temp14_input", H + "temp15_input"]);
    assert.deepEqual(nsTopo.temps["p1-cluster"], [H + "temp16_input", H + "temp17_input"]);
    assert.deepEqual(nsTopo.temps.gpu, [H + "temp5_input", H + "temp6_input", H + "temp7_input", H + "temp8_input"]);
});

t("a label is matched whole, a prefix only at the start, in channel order, on the first hwmon of that name by device", () => {
    const text = [
        "hwmon /sys/class/hwmon/hwmon1 smc /sys/devices/platform/a",
        "hwmon /sys/class/hwmon/hwmon4 smc /sys/devices/platform/b",
        // In the glob's order: temp10 before temp4.
        "label /sys/class/hwmon/hwmon1/temp10_label GPU Tg0A",
        "label /sys/class/hwmon/hwmon1/temp1_label Die",
        "label /sys/class/hwmon/hwmon1/temp2_label Die Max",
        "label /sys/class/hwmon/hwmon1/temp3_label Peak GPU Tg01",
        "label /sys/class/hwmon/hwmon1/temp4_label GPU Tg02",
        "label /sys/class/hwmon/hwmon1/power1_label GPU Tg03",
        "label /sys/class/hwmon/hwmon4/temp1_label Die"
    ].join("\n");
    const d = {
        temperatures: [
            { id: "die", source: { hwmon: "smc", label: "Die" } },
            { id: "gpu", source: { hwmon: "smc", labelPrefix: "GPU Tg" } }
        ]
    };
    const topo = P.parseTopo(text, d);
    assert.deepEqual(topo.temps.die, ["/sys/class/hwmon/hwmon1/temp1_input"]);
    assert.deepEqual(topo.temps.gpu, ["/sys/class/hwmon/hwmon1/temp4_input", "/sys/class/hwmon/hwmon1/temp10_input"]);
});

t("an amdgpu reader runs only for its kind: BrightFalls' APU unlisted is not read", () => {
    const d = { ...bf, gpus: [{ kind: "amdgpu-dgpu" }] };
    const topo = P.parseTopo(bfText, d);
    assert.equal(topo.igpu, null);
    assert.ok(topo.egpu);
    assert.ok(!P.sources(topo, d, "@locked@").some(s => s.key.startsWith("igpu")));
    assert.deepEqual(P.sections(d), ["cpu", "mem", "egpu", "storage"]);
});

t("NightSprings: fans by input, power by label, the drive's first namespace", () => {
    assert.deepEqual(nsTopo.fans, [H + "fan1_input", H + "fan2_input"]);
    assert.deepEqual(nsTopo.power, [H + "power1_input"]);
    assert.equal(nsTopo.block, "/sys/devices/platform/soc/393cc0000.nvme/nvme/nvme0/nvme0n1");
    assert.equal(nsTopo.nvme, "/sys/class/hwmon/hwmon3");
});

t("NightSprings: only the bar's SoC is read while closed, every 5 s", () => {
    assert.deepEqual(nsReads.filter(s => s.min === 0).map(s => [s.file, s.rate]), [[H + "temp9_input", "fast"]]);
});

t("NightSprings: the other temperatures from the hover list on; the drive no faster than 10 s", () => {
    const hover = nsReads.filter(s => s.min === 1);
    assert.equal(hover.filter(s => s.key.startsWith("temp_")).length, 3 + 3 + 2 + 4);
    assert.ok(hover.filter(s => s.key.startsWith("temp_")).every(s => s.rate === "fast"));
    assert.equal(nsReads.find(s => s.key === "nvmeTemp").rate, "slow");
});

t("NightSprings: each cluster's policy, no cpu0 limit, EPP, amdgpu, LACT or alarm file", () => {
    const files = nsReads.map(s => s.file);
    for (const p of [0, 2, 6])
        for (const f of ["scaling_cur_freq", "cpuinfo_max_freq", "scaling_max_freq", "scaling_governor"])
            assert.ok(files.includes(`/sys/devices/system/cpu/cpufreq/policy${p}/${f}`), `policy${p} ${f}`);
    assert.ok(!files.some(f => /cpu0\/cpufreq|energy_performance|gpu_metrics|lact|_alarm|k10temp|util|temperature_raw/.test(f)), files.join("\n"));
});

t("NightSprings: the GPU's two files, fans, power and AC only while open", () => {
    const at = key => nsReads.find(s => s.key === key);
    assert.equal(at("agxStats").file, "/sys/devices/platform/soc/406400000.gpu/agx_stats");
    assert.equal(at("agxMemory").file, "/sys/devices/platform/soc/406400000.gpu/gpu_memory");
    for (const k of ["agxStats", "agxMemory", "fan0", "fan1", "power0", "ac"])
        assert.equal(at(k).min, 2, k);
    assert.equal(at("ac").file, "/sys/class/power_supply/macsmc-ac/online");
});

t("NightSprings: sections cpu, mem, the GPU, storage", () => {
    assert.deepEqual(P.sections(ns), ["cpu", "mem", "gpu", "storage"]);
});

t("aurora: load, requested clock, power and memory; util and temperature not decoded", () => {
    const a = P.aurora(fixture("agx_stats"), fixture("gpu_memory"));
    assert.deepEqual(a, {
        busyNs: 7000000000, clockMHz: 1296, powerW: 4.25,
        resident: 1073741824 + 134217728, committed: 2147483648,
        limit: 45097156608, clientLimit: 33822867456
    });
});

t("aurora: a missing file gives null figures, not 0", () => {
    assert.ok(Object.values(P.aurora(null, null)).every(x => x === null));
    assert.equal(P.aurora("busy_ns 5\n", null).powerW, null);
});

t("gpuLoad: busy time over elapsed time, clamped; null without two readings", () => {
    assert.equal(P.gpuLoad(1e9, 1.25e9, 1000), 25);
    assert.equal(P.gpuLoad(0, 5e9, 1000), 100);
    assert.equal(P.gpuLoad(null, 1e9, 1000), null);
    assert.equal(P.gpuLoad(1e9, 1e9, 0), null);
});

t("highest: the largest reading read, null with none", () => {
    assert.equal(P.highest([41, null, 55.9, 40]), 55.9);
    assert.equal(P.highest([null, null]), null);
});

t("rpmText: fans at 0 are 0, a missing one is a dash", () => {
    assert.equal(P.rpmText([0, 0]), "0 · 0 rpm");
    assert.equal(P.rpmText([1499.6, null]), "1500 · – rpm");
    assert.equal(P.rpmText([null, null]), "–");
});

const nsHeat = (id, x) => {
    const temp = P.temperature(ns, id);
    return x === null || x === undefined || !temp ? 0 : x >= temp.hot ? 2 : x >= temp.warm ? 1 : 0;
};

t("NightSprings: hover rows from the described labels and limits; nothing read is a dash", () => {
    const s = { temps: { soc: 61.4, "e-cluster": 86, "p0-cluster": 101, "p1-cluster": null, gpu: 49.5 }, nvmeTemp: null };
    assert.deepEqual(P.hoverRows(ns, s, (k, x) => k === "nvme" ? 0 : nsHeat(k, x)), [
        ["SoC", "61 °C", 0], ["E cluster", "86 °C", 1], ["P0 cluster", "101 °C", 2],
        ["P1 cluster", "–", 0], ["GPU", "50 °C", 0], ["NVMe", "–", 0]
    ]);
});

t("NightSprings: the bar shows the SoC, nothing when it is not read", () => {
    assert.deepEqual(P.chip(ns, { temps: { soc: 100 } }, nsHeat), [[100, 2]]);
    assert.deepEqual(P.chip(ns, { temps: {} }, nsHeat), []);
});

// ---- The CPU section's thread bars --------------------------------------
const nsLoads = [92, 36, 22, 64, 18, 30, 88, 4, 9, 3];

t("NightSprings: its clusters say which kind of core they are", () => {
    assert.deepEqual(P.clusters(ns).map(c => [c.name, c.kind]), [["E", "efficiency"], ["P0", "performance"], ["P1", "performance"]]);
});

t("NightSprings: bars grouped E | P0 | P1, E cyan's role, busy above 80 % on every kind", () => {
    const b = P.threadBars(ns, nsLoads);
    assert.equal(b.grouped, true);
    assert.deepEqual(b.groups.map(g => [g.label, g.kind, g.bars.map(x => x.cpu)]), [
        ["E", "efficiency", [0, 1]], ["P0", "performance", [2, 3, 4, 5]], ["P1", "performance", [6, 7, 8, 9]]
    ]);
    assert.deepEqual(b.groups.flatMap(g => g.bars.map(x => x.role)), [
        "busy", "efficiency", "performance", "performance", "performance", "performance", "busy", "performance", "performance", "performance"
    ]);
    assert.deepEqual(b.groups.flatMap(g => g.bars.map(x => x.load)), nsLoads);
});

t("NightSprings: the hover names the CPU, its kind and its load", () => {
    const b = P.threadBars(ns, [91.6, 41.2, 0, 0, 0, 0, 0, 0, 0, 0]);
    assert.equal(b.groups[0].bars[0].tip, "cpu0 · efficiency · 92 %");
    assert.equal(b.groups[2].bars[3].tip, "cpu9 · performance · 0 %");
});

t("NightSprings: the legend counts each kind's CPUs, then busy", () => {
    assert.deepEqual(P.threadBars(ns, nsLoads).legend, [["efficiency ×2", "efficiency"], ["performance ×8", "performance"], ["busy > 80 %", "busy"]]);
});

t("a CPU no cluster names follows in a group of its own, unlabelled", () => {
    const d = { cpu: { clusters: [{ name: "E", cpus: [0, 1], kind: "efficiency" }] } };
    const b = P.threadBars(d, [10, 20, 30]);
    assert.deepEqual(b.groups.map(g => [g.label, g.kind, g.bars.map(x => [x.cpu, x.role, x.tip])]), [
        ["E", "efficiency", [[0, "efficiency", "cpu0 · efficiency · 10 %"], [1, "efficiency", "cpu1 · efficiency · 20 %"]]],
        ["", null, [[2, "plain", "cpu2 · 30 %"]]]
    ]);
    assert.deepEqual(b.legend, [["efficiency ×2", "efficiency"], ["busy > 80 %", "busy"]]);
});

t("loads not read yet: no bars and no legend", () => {
    assert.deepEqual(P.threadBars(ns, []), { grouped: true, groups: [], legend: [] });
});

// One core type: BrightFalls describes no clusters; clusters with no kind are
// treated the same. Either way the bars are today's: one flat row in CPU
// order, purple ("plain") and pink ("busy") above 80 %, no legend.
const flat = loads => ({ grouped: false, groups: [{ label: "", kind: null, bars: loads.map((l, cpu) => ({ cpu, kind: null, load: l, role: l > 80 ? "busy" : "plain", tip: "" })) }], legend: [] });
const bfLoads = [34, 12, 41, 8, 27, 7, 19, 6, 86, 14, 22, 9, 30, 5, 17, 11];

t("BrightFalls: one flat row, pink only above 80 %", () => {
    assert.deepEqual(P.threadBars(bf, bfLoads), flat(bfLoads));
    assert.equal(P.threadBars(bf, [80, 80.1]).groups[0].bars.map(x => x.role).join(), "plain,busy");
});

t("clusters with no kind: the same flat row", () => {
    const d = { cpu: { clusters: P.clusters(ns).map(({ kind, ...c }) => c) } };
    assert.deepEqual(P.threadBars(d, nsLoads), flat(nsLoads));
});

t("a thread not read draws at 0, as before", () => {
    const sparse = [50, , 90];
    assert.deepEqual(P.threadBars(bf, sparse).groups[0].bars.map(x => [x.load, x.role]), [[50, "plain"], [0, "plain"], [90, "busy"]]);
    assert.deepEqual(P.threadBars(ns, sparse).groups[0].bars.map(x => x.load), [50, 0]);
});

t("no description: the hover list and bar are empty, the base sections stay", () => {
    assert.deepEqual(P.hoverRows({}, {}, bfHeat), []);
    assert.deepEqual(P.chip(undefined, {}, bfHeat), []);
    assert.deepEqual(P.sections({}), ["cpu", "mem", "storage"]);
});

console.log(`ok: ${n} tests`);
