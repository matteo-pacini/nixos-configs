-- internal.lua (user/hypr) against a model of Hyprland 0.57's monitor
-- handling, case by case: monitor sets and hotplug steps in, the rule
-- changes internal.lua makes (`hl.monitor` calls) and the monitors left on
-- out.
-- Run: lua internal.lua <user/hypr directory>
--
-- The model follows the source (src/output/Monitor.cpp, src/state/
-- FallbackState.cpp, src/config/shared/monitor/MonitorRuleManager.cpp):
-- - monitor.added fires only for a monitor that comes on; monitor.removed
--   for one turned off or unplugged, while Hyprland still lists it, off;
-- - a rule from hl.monitor is applied later, at the next frame, never inside
--   the handler that set it;
-- - with no monitor on, the FALLBACK output comes on, and goes when a real
--   monitor comes on;
-- - a reload drops the handlers, runs the config again (its own rule for the
--   panel: on) and applies the rules at once.
local internalLua = arg[1] .. "/internal.lua"
local INTERNAL = "eDP-1"

local monitors -- connected outputs, in connection order: { name, enabled }
local handlers -- event name -> list of functions
local disabled -- the panel's rule: nil (none yet), true or false
local calls -- every hl.monitor call, as "eDP-1 off" / "eDP-1 on"
local pending -- an hl.monitor call not yet applied

local function find(name)
    for i, m in ipairs(monitors) do
        if m.name == name then
            return m, i
        end
    end
end

local function fire(event, monitor)
    for _, f in ipairs(handlers[event] or {}) do
        f(monitor)
    end
end

local function anyOn(except)
    for _, m in ipairs(monitors) do
        if m.enabled and m.name ~= except then
            return true
        end
    end
    return false
end

local function turnOff(m)
    m.enabled = false
    fire("monitor.removed", m)
    if m.name ~= "FALLBACK" and not anyOn() and not find("FALLBACK") then
        table.insert(monitors, { name = "FALLBACK", enabled = true })
        fire("monitor.added", find("FALLBACK"))
    end
end

local function turnOn(m)
    m.enabled = true
    fire("monitor.added", m)
    local fb, i = find("FALLBACK")
    if fb and m.name ~= "FALLBACK" then
        fb.enabled = false
        fire("monitor.removed", fb)
        table.remove(monitors, i)
    end
end

-- The next frame: the panel's rule takes effect.
local function apply()
    pending = false
    local m = find(INTERNAL)
    if m and m.enabled == disabled then
        if disabled then
            turnOff(m)
        else
            turnOn(m)
        end
    end
end

local function settle()
    local guard = 0
    while pending do
        guard = guard + 1
        assert(guard < 20, "the panel's rule never settles")
        apply()
    end
end

hl = {
    get_monitors = function(opts)
        assert(opts and opts.all == true, "internal.lua must list every monitor, off ones too")
        local list = {}
        for _, m in ipairs(monitors) do
            list[#list + 1] = { name = m.name, enabled = m.enabled }
        end
        return list
    end,
    on = function(event, f)
        handlers[event] = handlers[event] or {}
        table.insert(handlers[event], f)
    end,
    monitor = function(rule)
        assert(rule.output == INTERNAL, "a rule for another output: " .. tostring(rule.output))
        assert(type(rule.disabled) == "boolean", "the rule must set disabled")
        local keys = 0
        for _ in pairs(rule) do
            keys = keys + 1
        end
        assert(keys == 2, "the rule must set only output and disabled")
        disabled = rule.disabled
        calls[#calls + 1] = INTERNAL .. (rule.disabled and " off" or " on")
        pending = true
    end,
}

-- Runs the config: the host's rule for the panel (on), then internal.lua.
local function load()
    handlers = {}
    disabled = false
    dofile(internalLua).follow(INTERNAL)
end

local steps = {}
-- Hyprland starting: the config runs before any output exists.
function steps.start()
    monitors, calls, pending = {}, {}, false
    load()
end
-- Outputs plugged in at the same moment (no frame between them).
function steps.plug(...)
    for _, name in ipairs({ ... }) do
        table.insert(monitors, { name = name, enabled = false })
        local m = find(name)
        if name == INTERNAL then
            if not disabled then
                turnOn(m)
            end
        else
            turnOn(m)
        end
    end
end
-- Outputs unplugged at the same moment: the KVM takes both at once.
function steps.unplug(...)
    for _, name in ipairs({ ... }) do
        local m = find(name)
        if m.enabled then
            turnOff(m)
        else
            fire("monitor.removed", m)
        end
        table.remove(monitors, (select(2, find(name))))
    end
end
-- hyprctl reload: the rules are cleared, the config runs, the rules apply.
function steps.reload()
    load()
    apply()
end
-- One frame, then until nothing is pending.
function steps.frame()
    settle()
end

local function on()
    local names = {}
    for _, m in ipairs(monitors) do
        if m.enabled then
            names[#names + 1] = m.name
        end
    end
    table.sort(names)
    return table.concat(names, " ")
end

local cases = {
    {
        "start docked: the panel comes on first, then goes when the ASUS comes",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "plug", "ASUS", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
    },
    {
        "start undocked: the panel stays on, no rule change after the first",
        { { "start" }, { "plug", "eDP-1" }, { "frame" } },
        { "eDP-1 on" },
        "eDP-1",
    },
    {
        "the KVM takes both externals at once: the panel takes over",
        { { "start" }, { "plug", "eDP-1", "ASUS", "Dell" }, { "frame" }, { "unplug", "ASUS", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "the externals one at a time: the panel only after the last",
        {
            { "start" },
            { "plug", "eDP-1", "ASUS", "Dell" },
            { "frame" },
            { "unplug", "Dell" },
            { "frame" },
            { "unplug", "ASUS" },
            { "frame" },
        },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "an external back while the panel is on: the panel goes",
        {
            { "start" },
            { "plug", "eDP-1", "ASUS", "Dell" },
            { "frame" },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
            { "plug", "Dell" },
            { "frame" },
            { "plug", "ASUS" },
            { "frame" },
        },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
    },
    {
        "only the Dell: the panel off",
        { { "start" }, { "plug", "eDP-1", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "Dell",
    },
    {
        "only the ASUS: the panel off",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS",
    },
    {
        "the dock unplugged with only the ASUS on it",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "frame" }, { "unplug", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "a reload while docked: the config's rule is corrected at once, no flash",
        { { "start" }, { "plug", "eDP-1", "ASUS", "Dell" }, { "frame" }, { "reload" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 off" },
        "ASUS Dell",
    },
    {
        "a reload while undocked: the panel stays on",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "reload" }, { "frame" } },
        { "eDP-1 on", "eDP-1 on" },
        "eDP-1",
    },
    {
        "after a reload the new handlers follow the next unplug",
        {
            { "start" },
            { "plug", "eDP-1", "ASUS", "Dell" },
            { "frame" },
            { "reload" },
            { "frame" },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
        },
        { "eDP-1 on", "eDP-1 off", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "the externals unplugged before the panel's rule took effect",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "unplug", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
}

local failed = 0
for _, case in ipairs(cases) do
    local name, script, wantCalls, wantOn = case[1], case[2], case[3], case[4]
    local ok, err = pcall(function()
        for _, step in ipairs(script) do
            steps[step[1]](table.unpack(step, 2))
        end
    end)
    local gotCalls = table.concat(calls or {}, ", ")
    local got = ok and (gotCalls .. " | " .. on()) or ("error: " .. tostring(err))
    local want = table.concat(wantCalls, ", ") .. " | " .. wantOn
    if got == want then
        print("ok   " .. name)
    else
        print("FAIL " .. name)
        print("     want " .. want)
        print("     got  " .. got)
        failed = 1
    end
end

-- wanted() on its own: the FALLBACK output and an output that is off never
-- count as an external.
local M = dofile(internalLua)
local function check(name, want, got)
    if want == got then
        print("ok   " .. name)
    else
        print("FAIL " .. name)
        failed = 1
    end
end
check("wanted: only the panel", true, M.wanted({ { name = "eDP-1", enabled = true } }, "eDP-1"))
check("wanted: FALLBACK is no external", true, M.wanted({ { name = "FALLBACK", enabled = true } }, "eDP-1"))
check("wanted: an external connected but off is no external", true,
    M.wanted({ { name = "DP-1", enabled = false } }, "eDP-1"))
check("wanted: an external on", false, M.wanted({ { name = "DP-2", enabled = true } }, "eDP-1"))

os.exit(failed)
