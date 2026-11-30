// Which workspaces the bar offers on a monitor. Plain JavaScript so node can
// run it too.

// The workspaces bound to one monitor, sorted. `map` is host.json's
// workspaceMonitors: each key is the monitor's match in custom.desk.monitors,
// a connector name ("DP-1") or "desc:" and the start of its description, as
// Hyprland matches them. `name` is the monitor's connector, `description`
// Hyprland's "make model serial" for it. A connector key wins over a "desc:"
// one. On the `internal` monitor (host.json's internalOutput, absent on a host
// without one) every workspace in the map: it is on only while no other
// monitor is, so it holds them all.
function own(map, name, description, internal) {
    if (internal && name === internal) {
        const all = new Set();
        for (const key of Object.keys(map))
            for (const id of map[key])
                all.add(id);
        return Array.from(all).sort((a, b) => a - b);
    }
    if (map[name] !== undefined)
        return map[name];
    for (const key of Object.keys(map)) {
        const start = key.startsWith("desc:") ? key.slice(5).trim() : "";
        if (start !== "" && (description ?? "").startsWith(start))
            return map[key];
    }
    return [];
}

if (typeof module !== "undefined")
    module.exports = { own };
