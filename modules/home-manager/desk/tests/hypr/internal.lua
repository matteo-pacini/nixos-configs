-- internal.lua (user/hypr) against a model of Hyprland 0.57's monitor and
-- workspace handling, case by case: monitor sets, hotplug steps and the
-- user's workspace switches in; the rule changes internal.lua makes
-- (`hl.monitor` calls), the monitors left on and their workspaces out.
-- Run: lua internal.lua <user/hypr directory> <NightSprings-NixOS' host.lua>
--
-- With host.lua's `kvm`, kvm.lua too: the externals' rules it sets (from
-- `hyprctl eval`, as desk-kvm calls it), its state file and its reading of
-- DRM's connectors, which the model fakes.
--
-- With host.lua's `lid`, the lid too: logind's LidClosed read at each load
-- (faked), and the switch binds internal.lua sets, fired as Hyprland fires
-- them (src/keybinds/Manager.cpp onSwitchOnEvent: "switch:on:<name>" for a
-- lid closed, "switch:off:<name>" for open).
--
-- With host.lua's `lidLock`, the AC supply's `online` file: a stand-in file
-- the cases write ("1", "0") or remove, read by internal.lua's own
-- onBattery(); the lock command it runs through hl.dsp.exec_cmd is
-- recorded among the rule changes, in order, as "lock".
--
-- The model follows the source (src/output/Monitor.cpp, src/state/
-- FallbackState.cpp, src/state/MonitorState.cpp, src/config/shared/monitor/
-- MonitorRuleManager.cpp, src/state/workspace/{LifecyclePolicy,
-- LifecyclePolicyAdapter,PlacementController,State}.cpp,
-- src/config/shared/actions/ConfigActions.cpp):
-- - monitor.added fires only for a monitor that comes on, after Hyprland has
--   given it its workspaces; monitor.removed for one turned off or
--   unplugged, while Hyprland still lists it, off, after it has handed its
--   workspaces to the first monitor left on (none: they are orphaned);
-- - a rule from hl.monitor is applied later, at the next frame, never inside
--   the handler that set it; work Hyprland defers (doLater) runs first;
-- - with no monitor on, the FALLBACK output comes on (deferred), and goes
--   (deferred) when a real monitor comes on;
-- - a workspace lives while it has windows or a monitor shows it: an empty
--   one is destroyed when its monitor shows another or goes;
-- - a monitor that comes on shows, in order: the workspace it showed last
--   (if it still exists), its rule's default workspace, or the lowest free
--   id no rule binds to another monitor; it takes back the workspaces it
--   held when it went, and orphaned ones if it is FALLBACK or the only real
--   monitor on; then, deferred, every monitor takes the workspaces its rules
--   bind to it;
-- - a workspace moved away from the monitor showing it leaves a gap, plugged
--   with another workspace on that monitor or a new one;
-- - workspace.active fires on a dispatcher's switch and a plugged gap, not
--   on the workspaces Hyprland shows at a hotplug;
-- - a rule from hl.monitor for an output that has one keeps the keys it
--   does not set (src/config/lua/bindings/LuaBindingsConfigRules.cpp);
-- - a reload drops the handlers and the rules set since (eval's too), runs
--   the config again (host.lua's rules, kvm.lua, then internal.lua) and
--   applies the rules at once;
-- - an output whose rule is disabled stays listed, off; a rule applied at a
--   frame turns a listed output off or on (MonitorRuleManager.cpp
--   ensureMonitorStatus), whichever output it is;
-- - a monitor's description is read from its EDID when DRM connects it
--   (aquamarine's SDRMConnector::connect) and kept while it stays connected;
--   one connected with no EDID has none, and no `desc:` rule, monitor or
--   workspace, matches it (Monitor.cpp matchesStaticSelector);
-- - hl.monitor replaces the rule for the same output and appends it; the
--   last rule that matches an output wins (MonitorRuleManager.cpp add, get).
local internalLua = arg[1] .. "/internal.lua"
local kvmLua = arg[1] .. "/kvm.lua"
local hostLua = arg[2]
-- internal.lua requires lock.lua, as Hyprland finds it beside the entry point.
package.path = arg[1] .. "/?.lua;" .. package.path
local LOCK = dofile(arg[1] .. "/lock.lua")
local AC_FILE = (os.getenv("TMPDIR") or "/tmp") .. "/hypr-internal-ac-online"
local INTERNAL = "eDP-1"
local FALLBACK = "FALLBACK"

-- NightSprings-NixOS' workspace rules: 1-5 on the ASUS, 6-10 on the Dell,
-- 1 and 6 their defaults.
local function boundTo(id)
    if type(id) ~= "number" then
        return nil
    elseif id >= 1 and id <= 5 then
        return "ASUS"
    elseif id >= 6 and id <= 10 then
        return "Dell"
    end
end
local DEFAULT = { ASUS = 1, Dell = 6 }
-- The externals' descriptions, from host.lua's `kvm` selectors: the one
-- starting with the model's name.
local DESCRIPTION = {}
local PANEL = "Apple Computer Inc Apple Panel 5abf510f"
local KVM_STATE = (os.getenv("TMPDIR") or "/tmp") .. "/hypr-internal-kvm-away"

local monitors -- connected outputs, in connection order: { name, description, enabled, active }
local enabled -- Hyprland's list of monitors on, in the order they came on
local workspaces -- in creation order: { key (number, or "name:…"), monitor, windows }
local focus -- the focused monitor's name
local remembered -- monitor name -> the workspace key it showed when it went
local returns -- workspace key -> the monitor it was on when that went
local handlers -- event name -> list of functions
local later -- deferred work (Hyprland's doLater)
local fallbackOn, fallbackQueued
local disabled -- the panel's rule: true or false
local panelRule -- the panel's whole rule: host.lua's, `disabled` from internal.lua
local loadingHost -- host.lua's monitors() is running
local calls -- every hl.monitor call, as "eDP-1 off" / "eDP-1 on", and "lock"
local pending -- an hl.monitor call not yet applied
local rules -- the externals' rules set since the config ran (kvm.lua), in Hyprland's order: { output, disabled }
local dark -- an external's name -> true: on in Hyprland, but DRM gives it no CRTC
local binds -- key string -> the function hl.bind was given
local lidClosed -- what logind answers for LidClosed
local lidName -- host.lua's `lid`
local noLidLock -- the config runs as if host.lua had no `lidLock`

local function find(name)
    for i, m in ipairs(monitors) do
        if m.name == name then
            return m, i
        end
    end
end

local function isOn(name)
    for _, n in ipairs(enabled) do
        if n == name then
            return true
        end
    end
    return false
end

-- Whether `name` is connected with a description, which `desc:` rules match.
local function named(name)
    local m = find(name)
    return m ~= nil and m.description ~= ""
end

local function ws(key)
    for _, w in ipairs(workspaces) do
        if w.key == key then
            return w
        end
    end
end

local function fire(event, ...)
    for _, f in ipairs(handlers[event] or {}) do
        f(...)
    end
end

-- Hyprland's Lua objects, as plain tables read at the time of the call.
local function luaMonitor(m)
    return {
        name = m.name,
        description = m.description,
        enabled = m.enabled,
        active_workspace = m.active and { id = type(m.active) == "number" and m.active or nil } or nil,
    }
end
local function luaWorkspace(w)
    local m = w.monitor and find(w.monitor)
    return { id = type(w.key) == "number" and w.key or nil, monitor = m and luaMonitor(m) or nil }
end

-- Workspaces with no windows and no monitor showing them are destroyed.
local function collect()
    local shown = {}
    for _, m in ipairs(monitors) do
        if m.active ~= nil then
            shown[m.active] = true
        end
    end
    for i = #workspaces, 1, -1 do
        local w = workspaces[i]
        if w.windows == 0 and not shown[w.key] then
            table.remove(workspaces, i)
            returns[w.key] = nil
            for name, key in pairs(remembered) do
                if key == w.key then
                    remembered[name] = nil
                end
            end
        end
    end
end

-- CState::createNumbered: on the monitor a rule binds it to, if that is on.
local function create(key, monitor)
    local bound = boundTo(key)
    workspaces[#workspaces + 1] =
        { key = key, monitor = (bound and isOn(bound) and named(bound)) and bound or monitor, windows = 0 }
    return workspaces[#workspaces]
end

-- Monitor::changeWorkspace; `emit` when not internal and not noFocus.
local function show(m, key, emit)
    if m.active == key then
        return
    end
    m.active = key
    if emit then
        fire("workspace.active", luaWorkspace(ws(key)))
    end
end

-- CPlacementController::moveWorkspaceToMonitor.
local function move(w, target, replace, carryFocus)
    if w.monitor == target then
        return
    end
    local old = w.monitor and find(w.monitor)
    local switching = old and old.active == w.key
    if replace and switching then
        local nextKey
        for _, o in ipairs(workspaces) do
            if o.monitor == old.name and o.key ~= w.key then
                nextKey = o.key
                break
            end
        end
        if not nextKey then
            local id = 1
            while ws(id) or (boundTo(id) and isOn(boundTo(id)) and named(boundTo(id)) and boundTo(id) ~= old.name) do
                id = id + 1
            end
            nextKey = create(id, old.name).key
        end
        show(old, nextKey, not (carryFocus or old.name ~= focus))
    end
    w.monitor = target
    if carryFocus and switching and old.name == focus then
        find(target).active = w.key
        focus = target
    end
end

-- CMonitorLifecyclePolicy::monitorConnected.
local function lifecycleConnected(m)
    local present = { [m.name] = true }
    local real = m.name == FALLBACK and 0 or 1
    for _, n in ipairs(enabled) do
        if not present[n] then
            present[n] = true
            real = real + (n == FALLBACK and 0 or 1)
        end
    end
    for _, w in ipairs({ table.unpack(workspaces) }) do
        local returning = returns[w.key] == m.name
        local orphaned = not (w.monitor and present[w.monitor])
        if returning or (orphaned and (m.name == FALLBACK or real == 1)) then
            move(w, m.name, true, false)
            if returning then
                returns[w.key] = nil
            end
        end
    end
    local key = remembered[m.name]
    if key and ws(key) then
        move(ws(key), m.name, true, false)
        show(m, key, false)
        return
    end
    if m.active then
        return
    end
    key = m.name ~= FALLBACK and named(m.name) and DEFAULT[m.name] or nil
    if not key then
        key = 1
        while ws(key) or (boundTo(key) and not (boundTo(key) == m.name and named(m.name))) do
            key = key + 1
        end
    end
    if not ws(key) then
        create(key, m.name)
    else
        move(ws(key), m.name, true, false)
    end
    show(m, key, false)
end

-- FallbackState: entering or leaving fallback is deferred, once.
local connect, disconnect
local function setFallback(active)
    if active == fallbackOn then
        return
    end
    fallbackOn = active
    if fallbackQueued then
        return
    end
    fallbackQueued = true
    later[#later + 1] = function()
        fallbackQueued = false
        local fb = find(FALLBACK)
        if fallbackOn == (fb ~= nil) then
            return
        end
        if fallbackOn then
            table.insert(monitors, { name = FALLBACK, enabled = false })
            connect(find(FALLBACK))
        else
            disconnect(fb)
            table.remove(monitors, (select(2, find(FALLBACK))))
        end
    end
end

-- Every monitor takes the workspaces its rules bind to it.
local function ensureAssigned()
    for _, w in ipairs({ table.unpack(workspaces) }) do
        local bound = boundTo(w.key)
        if bound and isOn(bound) and named(bound) and w.monitor ~= bound then
            move(w, bound, true, true)
        end
    end
    collect()
end

-- CMonitor::onConnect for a monitor that comes on.
function connect(m)
    later[#later + 1] = ensureAssigned
    m.enabled = true
    if m.name == INTERNAL then
        m.rule = {}
        for k, v in pairs(panelRule) do
            m.rule[k] = v
        end
    end
    lifecycleConnected(m)
    collect()
    if not focus or not isOn(focus) then
        focus = m.name
    end
    enabled[#enabled + 1] = m.name
    if fallbackOn and m.name ~= FALLBACK then
        setFallback(false)
    end
    fire("monitor.added", luaMonitor(m))
end

-- CMonitor::onDisconnect for a monitor that is on.
function disconnect(m)
    local backup
    for _, n in ipairs(enabled) do
        if n ~= m.name then
            backup = n
            break
        end
    end
    if m.active then
        remembered[m.name] = m.active
    end
    local present = {}
    for _, n in ipairs(enabled) do
        present[n] = true
    end
    for _, w in ipairs({ table.unpack(workspaces) }) do
        local onIt = w.monitor == m.name
        if onIt or not (w.monitor and present[w.monitor]) then
            if onIt and m.name ~= FALLBACK and returns[w.key] == nil then
                returns[w.key] = m.name
            end
            if backup then
                move(w, backup, false, false)
            end
        end
    end
    if not backup then
        focus = nil
    end
    m.enabled = false
    m.active = nil
    collect()
    if focus == m.name then
        focus = backup
    end
    for i, n in ipairs(enabled) do
        if n == m.name then
            table.remove(enabled, i)
            break
        end
    end
    if m.name ~= FALLBACK and #enabled == 0 then
        setFallback(true)
    end
    fire("monitor.removed", luaMonitor(m))
end

local function ruleDisabled(name)
    if name == INTERNAL then
        return disabled
    end
    local m = find(name)
    for i = #rules, 1, -1 do
        local r = rules[i]
        if r.output == name or (m.description ~= "" and r.output == "desc:" .. DESCRIPTION[name]) then
            return r.disabled
        end
    end
    return false
end

-- The next frame: deferred work, then the rules take effect, output by
-- output in connection order.
local function apply()
    pending = false
    for _, m in ipairs({ table.unpack(monitors) }) do
        if m.name ~= FALLBACK and find(m.name) and m.enabled == ruleDisabled(m.name) then
            if m.enabled then
                disconnect(m)
            else
                connect(m)
            end
        end
    end
end

local function settle()
    local guard = 0
    repeat
        guard = guard + 1
        assert(guard < 50, "never settles")
        while #later > 0 do
            table.remove(later, 1)()
        end
        apply()
    until #later == 0 and not pending
end

-- Actions::changeWorkspace(string), what hl.dsp.focus({ workspace }) runs.
local function changeWorkspace(key)
    local m = focus and find(focus)
    if not m then
        return
    end
    local w = ws(key) or create(key, m.name)
    if not m.active then
        collect()
        return
    end
    local owner = find(w.monitor)
    focus = owner.name
    show(owner, w.key, true)
    collect()
end

hl = {
    get_monitors = function(opts)
        assert(opts and opts.all == true, "internal.lua must list every monitor, off ones too")
        local list = {}
        for _, m in ipairs(monitors) do
            list[#list + 1] = luaMonitor(m)
        end
        return list
    end,
    on = function(event, f)
        handlers[event] = handlers[event] or {}
        table.insert(handlers[event], f)
    end,
    monitor = function(rule)
        if loadingHost then
            if rule.output == INTERNAL then
                panelRule = rule
            end
            return
        end
        assert(type(rule.disabled) == "boolean", "the rule must set disabled")
        local keys = 0
        for _ in pairs(rule) do
            keys = keys + 1
        end
        assert(keys == 2, "the rule must set only output and disabled")
        local name
        if rule.output == INTERNAL then
            name = INTERNAL
            disabled = rule.disabled
            panelRule.disabled = rule.disabled
        else
            for n, description in pairs(DESCRIPTION) do
                if rule.output == "desc:" .. description then
                    name = n
                elseif rule.output == n then
                    name = n .. " by name"
                end
            end
            assert(name, "a rule for another output: " .. tostring(rule.output))
            for i, r in ipairs(rules) do
                if r.output == rule.output then
                    table.remove(rules, i)
                    break
                end
            end
            rules[#rules + 1] = { output = rule.output, disabled = rule.disabled }
        end
        calls[#calls + 1] = name .. (rule.disabled and " off" or " on")
        pending = true
    end,
    notification = {
        create = function(args)
            assert(
                type(args.text) == "string" and type(args.duration) == "number",
                "a notification needs text and duration"
            )
        end,
    },
    dsp = {
        focus = function(args)
            assert(args.workspace ~= nil, "only hl.dsp.focus({ workspace }) is modelled")
            local key = args.workspace
            if type(key) == "string" and not key:find("^name:") then
                key = assert(tonumber(key), "a workspace selector: " .. key)
            end
            return function()
                changeWorkspace(key)
            end
        end,
        exec_cmd = function(cmd)
            assert(cmd == LOCK, "only the lock command is modelled: " .. tostring(cmd))
            return function()
                calls[#calls + 1] = "lock"
            end
        end,
    },
    dispatch = function(dispatcher)
        dispatcher()
    end,
    bind = function(keys, f, opts)
        assert(type(f) == "function", "a bind needs a function")
        assert(
            opts and opts.locked and opts.ignore_mods and opts.dont_inhibit,
            "a switch bind must fire while locked, with keys held and while shortcuts are inhibited"
        )
        assert(binds[keys] == nil, "bound twice: " .. keys)
        binds[keys] = f
    end,
    workspace_rule = function()
        assert(loadingHost, "a workspace rule outside host.lua")
    end,
}

-- DRM's view of a connector, for kvm.lua: connected while plugged, a CRTC
-- while Hyprland has it on unless it is dark.
local function drm(name)
    local m = find(name)
    if not m or name == FALLBACK then
        return nil
    end
    return "connected", (m.enabled and not dark[name]) and "enabled" or "disabled"
end

-- Runs the config as monitors.lua does: host.lua's rules, kvm.lua, then
-- internal.lua.
local function load()
    handlers = {}
    rules = {}
    binds = {}
    loadingHost = true
    local host = dofile(hostLua)
    lidName = host.lid
    host.monitors()
    loadingHost = false
    assert(panelRule, "host.lua has no rule for " .. INTERNAL)
    disabled = panelRule.disabled == true
    if type(host.kvm) == "table" then
        for _, selector in ipairs(host.kvm) do
            for _, name in ipairs({ "ASUS", "Dell" }) do
                if selector:sub(6, 5 + #name) == name then
                    DESCRIPTION[name] = selector:sub(6)
                end
            end
        end
        dofile(kvmLua).setup(host.kvm, { state = KVM_STATE, drm = drm })
    end
    local M = dofile(internalLua)
    local lidLock = not noLidLock and host.lidLock or nil
    M.follow(INTERNAL, host.lid, lidLock, {
        lidClosed = function()
            return lidClosed
        end,
        onBattery = function(path)
            assert(path == host.lidLock, "onBattery read another file: " .. tostring(path))
            return M.onBattery(AC_FILE)
        end,
    })
end

local steps = {}
-- Hyprland starting: the config runs before any output exists.
-- `away`: with the state file from an earlier session's away(); `closed`:
-- with the lid closed; `noLock`: as if host.lua had no `lidLock`. The AC
-- supply starts online.
function steps.start(away, closed, noLock)
    lidClosed = closed == true
    noLidLock = noLock == true
    steps.ac("1")
    monitors, enabled, workspaces, focus = {}, {}, {}, nil
    remembered, returns, later = {}, {}, {}
    fallbackOn, fallbackQueued = false, false
    calls, pending = {}, false
    dark = {}
    os.remove(KVM_STATE)
    if away then
        assert(io.open(KVM_STATE, "w")):close()
    end
    load()
end
-- Outputs plugged in at the same moment (no frame between them).
local function plug(names, description)
    for _, name in ipairs(names) do
        table.insert(monitors, { name = name, description = description(name), enabled = false })
        if not ruleDisabled(name) then
            connect(find(name))
        end
    end
end
function steps.plug(...)
    plug({ ... }, function(name)
        return name == INTERNAL and PANEL or DESCRIPTION[name]
    end)
end
-- Externals DRM connects with no EDID: the KVM away, holding their hot-plug.
function steps.plugBlind(...)
    plug({ ... }, function()
        return ""
    end)
end
-- Outputs unplugged at the same moment: the KVM takes both at once.
function steps.unplug(...)
    for _, name in ipairs({ ... }) do
        local m = find(name)
        if m.enabled then
            disconnect(m)
        else
            fire("monitor.removed", luaMonitor(m))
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
-- The user presses SUPER + id.
function steps.switch(id)
    hl.dispatch(hl.dsp.focus({ workspace = id }))
end
-- `hyprctl eval <code>`, as desk-kvm sends it.
function steps.eval(code)
    -- _G's: the model's own load() runs the config.
    assert(_G.load(code))()
end
-- The DCP never lights an external: DRM gives it no CRTC while Hyprland has
-- it on.
function steps.dark(name)
    dark[name] = true
end
-- The lid closes or opens: logind's answer changes, and Hyprland runs the
-- switch's bind for the new state.
function steps.lid(state)
    assert(state == "closed" or state == "open", "lid: closed or open")
    lidClosed = state == "closed"
    local f = assert(binds[(lidClosed and "switch:on:" or "switch:off:") .. lidName], "no bind for the lid")
    f()
end
-- The AC supply's `online` file reads `state` ("1", "0"), or is gone
-- ("missing").
function steps.ac(state)
    os.remove(AC_FILE)
    if state ~= "missing" then
        local f = assert(io.open(AC_FILE, "w"))
        f:write(state .. "\n")
        f:close()
    end
end
-- A window opens on workspace id.
function steps.window(id)
    local w = assert(ws(id), "no workspace " .. id)
    w.windows = w.windows + 1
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

-- Each monitor on: "name=shown (every workspace on it)", sorted by name.
local function shown()
    local out = {}
    local names = {}
    for _, m in ipairs(monitors) do
        if m.enabled then
            names[#names + 1] = m.name
        end
    end
    table.sort(names)
    for _, name in ipairs(names) do
        local keys = {}
        for _, w in ipairs(workspaces) do
            if w.monitor == name then
                keys[#keys + 1] = w.key
            end
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        for i, k in ipairs(keys) do
            keys[i] = tostring(k)
        end
        out[#out + 1] = name .. "=" .. tostring(find(name).active) .. " (" .. table.concat(keys, " ") .. ")"
    end
    return table.concat(out, ", ")
end

local docked = { { "start" }, { "plug", "eDP-1", "ASUS", "Dell" }, { "frame" } }
local function after(prefix, rest)
    local script = { table.unpack(prefix) }
    for _, step in ipairs(rest) do
        script[#script + 1] = step
    end
    return script
end
local function seq(...)
    local script = {}
    for _, part in ipairs({ ... }) do
        for _, step in ipairs(part) do
            script[#script + 1] = step
        end
    end
    return script
end
-- desk-kvm, as it calls kvm.lua: `away` when the hub goes; `back` (and
-- `start` with the hub there) back(), then a few seconds later off() and,
-- a second after that, on().
local away = { { "eval", "desk_kvm.away()" }, { "frame" } }
local back = {
    { "eval", "desk_kvm.back()" },
    { "frame" },
    { "eval", "desk_kvm.off()" },
    { "frame" },
    { "eval", "desk_kvm.on()" },
    { "frame" },
}

-- A session started while the KVM is away, holding the externals' hot-plug:
-- Hyprland adds the outputs present at its start in one go, the externals
-- with no EDID; desk-kvm's `start` finds no hub and calls away().
local startBlind = { { "start" }, { "plug", "eDP-1" }, { "plugBlind", "ASUS", "Dell" }, { "frame" } }
local undocked = { { "start" }, { "plug", "eDP-1" }, { "frame" } }
local closeLid = { { "lid", "closed" }, { "frame" } }
local battery = { { "ac", "0" } }
local openLid = { { "lid", "open" }, { "frame" } }
local blindCalls =
    { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "ASUS by name off", "Dell by name off", "eDP-1 on" }
local function plus(list, ...)
    local all = { table.unpack(list) }
    for _, c in ipairs({ ... }) do
        all[#all + 1] = c
    end
    return all
end

-- { name, steps, hl.monitor calls, monitors on, workspaces shown (optional) }
local cases = {
    {
        "start docked: the panel comes on first, then goes when the ASUS comes",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "plug", "ASUS", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "start undocked: the panel stays on, no rule change after the first, and shows 1, not 11",
        { { "start" }, { "plug", "eDP-1" }, { "frame" } },
        { "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "start with only the ASUS, after the panel: the ASUS shows 1, nothing else",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "plug", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS",
        "ASUS=1 (1)",
    },
    {
        "start with only the Dell, after the panel: the Dell shows 6, nothing else",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "plug", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "Dell",
        "Dell=6 (6)",
    },
    {
        "start undocked, a window on 1, then docked: the ASUS shows 1 with it, the Dell 6",
        {
            { "start" },
            { "plug", "eDP-1" },
            { "frame" },
            { "window", 1 },
            { "plug", "ASUS", "Dell" },
            { "frame" },
        },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "start undocked, docked, then the KVM away: the panel shows 1",
        {
            { "start" },
            { "plug", "eDP-1" },
            { "frame" },
            { "plug", "ASUS", "Dell" },
            { "frame" },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
        },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "the KVM takes both externals at once: the panel takes over",
        after(docked, { { "unplug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "the externals one at a time: the panel only after the last",
        after(docked, { { "unplug", "Dell" }, { "frame" }, { "unplug", "ASUS" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "an external back while the panel is on: the panel goes",
        after(docked, {
            { "unplug", "ASUS", "Dell" },
            { "frame" },
            { "plug", "Dell" },
            { "frame" },
            { "plug", "ASUS" },
            { "frame" },
        }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "only the Dell: the panel off",
        { { "start" }, { "plug", "eDP-1", "Dell" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "Dell",
        "Dell=6 (6)",
    },
    {
        "only the ASUS: the panel off",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off" },
        "ASUS",
        "ASUS=1 (1)",
    },
    {
        "the dock unplugged with only the ASUS on it",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "frame" }, { "unplug", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "a reload while docked: the config's rule is corrected at once, no flash",
        after(docked, { { "reload" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "a reload while undocked: the panel stays on",
        { { "start" }, { "plug", "eDP-1" }, { "frame" }, { "reload" }, { "frame" } },
        { "eDP-1 on", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "after a reload the new handlers follow the next unplug",
        after(docked, { { "reload" }, { "frame" }, { "unplug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "the externals unplugged before the panel's rule took effect",
        { { "start" }, { "plug", "eDP-1", "ASUS" }, { "unplug", "ASUS" }, { "frame" } },
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
    },
    {
        "07:46:07: both externals at once, 1 and 6 empty and shown: the panel shows 1, not a new 12",
        after(docked, { { "unplug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "both at once after switching to 3, then 7: the panel shows 7",
        after(docked, { { "switch", 3 }, { "switch", 7 }, { "unplug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=7 (7)",
    },
    {
        "both at once with windows on 1, 2 and 6, last on 2: the panel shows 2 and holds all three",
        after(docked, {
            { "window", 1 },
            { "window", 6 },
            { "switch", 2 },
            { "window", 2 },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
        }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=2 (1 2 6)",
    },
    {
        "and back: each external takes its workspaces and shows the one it showed",
        after(docked, {
            { "window", 1 },
            { "window", 6 },
            { "switch", 2 },
            { "window", 2 },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
            { "plug", "ASUS", "Dell" },
            { "frame" },
        }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=2 (1 2), Dell=6 (6)",
    },
    {
        "07:46:07 and back: the externals show 1 and 6 again",
        after(docked, { { "unplug", "ASUS", "Dell" }, { "frame" }, { "plug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "a switch on the panel is not remembered: back to 7 after a round trip",
        after(docked, {
            { "switch", 7 },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
            { "switch", 4 },
            { "plug", "ASUS", "Dell" },
            { "frame" },
            { "unplug", "ASUS", "Dell" },
            { "frame" },
        }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=7 (7)",
    },
    {
        "KVM away with HPD held: the hub goes, the externals go off by rule, the panel takes over on 1",
        seq(docked, away),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "KVM away with HPD held after switching to 7: the panel shows 7",
        seq(docked, { { "switch", 7 } }, away),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=7 (7)",
    },
    {
        "KVM away with a clean HPD drop, then the hub goes: the panel on 1, the rules off",
        seq(docked, { { "unplug", "ASUS", "Dell" }, { "frame" } }, away),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "ASUS off", "Dell off" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "after a clean drop, the externals back before the hub: they stay off, the panel on",
        seq(docked, { { "unplug", "ASUS", "Dell" }, { "frame" } }, away, { { "plug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "ASUS off", "Dell off" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "and then the hub: the externals on 1 and 6, the panel off",
        seq(
            docked,
            { { "unplug", "ASUS", "Dell" }, { "frame" } },
            away,
            { { "plug", "ASUS", "Dell" }, { "frame" } },
            back
        ),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on", "ASUS off", "Dell off", "ASUS on", "Dell on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "return with HPD held: back() turns the externals on, 1 and 6 go back, the panel hands back",
        seq(docked, away, back),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on", "ASUS on", "Dell on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "return with windows on 1, 2 and 6, last on 2: each external shows what it showed",
        seq(docked, { { "window", 1 }, { "window", 6 }, { "switch", 2 }, { "window", 2 } }, away, back),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on", "ASUS on", "Dell on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=2 (1 2), Dell=6 (6)",
    },
    {
        "return with the Dell left dark: it is turned off and on once, and only once",
        seq(docked, away, { { "dark", "Dell" } }, back, { { "eval", "desk_kvm.on()" }, { "frame" } }),
        {
            "eDP-1 on",
            "eDP-1 off",
            "ASUS off",
            "Dell off",
            "eDP-1 on",
            "ASUS on",
            "Dell on",
            "eDP-1 off",
            "Dell off",
            "Dell on",
        },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "off() while away turns nothing off",
        seq(docked, away, { { "eval", "desk_kvm.off()" }, { "frame" }, { "eval", "desk_kvm.on()" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "the hub gone between off() and on(): on() turns nothing back on",
        seq(docked, { { "dark", "Dell" }, { "eval", "desk_kvm.off()" }, { "frame" } }, away, {
            { "eval", "desk_kvm.on()" },
            { "frame" },
        }),
        { "eDP-1 on", "eDP-1 off", "Dell off", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "a reload while away: the state file keeps the externals off, the panel on",
        seq(docked, away, { { "reload" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "a reload while away, then back, then a reload: nothing of the away state is left",
        seq(docked, away, { { "reload" }, { "frame" } }, back, { { "reload" }, { "frame" } }),
        {
            "eDP-1 on",
            "eDP-1 off",
            "ASUS off",
            "Dell off",
            "eDP-1 on",
            "ASUS off",
            "Dell off",
            "eDP-1 on",
            "ASUS on",
            "Dell on",
            "eDP-1 off",
            "eDP-1 off",
        },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "a reload after a return: the externals stay on, no rule for them",
        seq(docked, away, back, { { "reload" }, { "frame" } }),
        {
            "eDP-1 on",
            "eDP-1 off",
            "ASUS off",
            "Dell off",
            "eDP-1 on",
            "ASUS on",
            "Dell on",
            "eDP-1 off",
            "eDP-1 off",
        },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "session start, the ASUS connected but never lit: it is turned off and on once",
        seq({ { "start" }, { "dark", "ASUS" }, { "plug", "eDP-1", "ASUS", "Dell" }, { "frame" } }, back),
        { "eDP-1 on", "eDP-1 off", "ASUS on", "Dell on", "ASUS off", "ASUS on" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "session start, both lit: nothing is turned off",
        seq(docked, back),
        { "eDP-1 on", "eDP-1 off", "ASUS on", "Dell on" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "session start while away, HPD held, no EDID: the externals off by connector, the panel on 1",
        seq(startBlind, away),
        blindCalls,
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "the same with the state file there at load: the externals go off as they come",
        seq({ { "start", true }, { "plug", "eDP-1" }, { "plugBlind", "ASUS", "Dell" }, { "frame" } }, away),
        {
            "ASUS off",
            "Dell off",
            "eDP-1 on",
            "ASUS by name off",
            "eDP-1 off",
            "Dell by name off",
            "eDP-1 on",
            "ASUS off",
            "Dell off",
        },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "then the KVM back, DRM connecting them again with their EDID: 1 and 6 on the ASUS and the Dell",
        seq(startBlind, away, { { "unplug", "ASUS", "Dell" }, { "plug", "ASUS", "Dell" }, { "frame" } }, back),
        plus(blindCalls, "ASUS by name on", "Dell by name on", "ASUS on", "Dell on", "eDP-1 off"),
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "then the KVM back with HPD still held, still no EDID: the externals on, on no workspace from 1 to 10",
        seq(startBlind, away, back),
        plus(blindCalls, "ASUS by name on", "Dell by name on", "ASUS on", "Dell on", "eDP-1 off"),
        "ASUS Dell",
        "ASUS=11 (11), Dell=12 (12)",
    },
    {
        "session start with the KVM present, as Hyprland adds the outputs: unchanged",
        seq({ { "start" }, { "plug", "eDP-1" }, { "plug", "ASUS", "Dell" }, { "frame" } }, back),
        { "eDP-1 on", "eDP-1 off", "ASUS on", "Dell on" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "session start while away with a clean HPD drop: the panel on 1",
        seq({ { "start" }, { "plug", "eDP-1" }, { "frame" } }, away),
        { "eDP-1 on", "ASUS off", "Dell off" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "and the KVM back: 1 and 6 on the ASUS and the Dell",
        seq({ { "start" }, { "plug", "eDP-1" }, { "frame" } }, away, { { "plug", "ASUS", "Dell" }, { "frame" } }, back),
        { "eDP-1 on", "ASUS off", "Dell off", "ASUS on", "Dell on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "lid closed undocked: the panel off, FALLBACK holds the session",
        seq(undocked, closeLid),
        { "eDP-1 on", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed on 3 undocked, then open: the panel back on 3",
        seq(undocked, { { "switch", 3 } }, closeLid, openLid),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=3 (3)",
    },
    {
        "lid closed on 3 with a window there, then open: the panel on 3 with it",
        seq(undocked, { { "switch", 3 }, { "window", 3 } }, closeLid, openLid),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=3 (3)",
    },
    {
        "lid closed docked: no rule change, the externals keep 1 and 6",
        seq(docked, closeLid),
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "lid opened docked: no rule change",
        seq(docked, closeLid, openLid),
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "lid closed, then the KVM away with HPD held: the panel stays off, FALLBACK",
        seq(docked, closeLid, away),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed, the KVM takes both externals: the panel stays off, FALLBACK",
        seq(docked, closeLid, { { "unplug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed after switching to 7, the KVM away, the lid opens: the panel takes over on 7",
        seq(docked, { { "switch", 7 } }, closeLid, away, openLid),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=7 (7)",
    },
    {
        "lid closed, the KVM away and back: the externals on 1 and 6, the panel never on",
        seq(docked, closeLid, away, back),
        { "eDP-1 on", "eDP-1 off", "ASUS off", "Dell off", "ASUS on", "Dell on" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "lid closed undocked, then docked: the externals take 1 and 6, the panel stays off",
        seq(undocked, closeLid, { { "plug", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "session start with the lid closed, undocked: the panel never on; the lid opens: on 1",
        seq({ { "start", false, true }, { "plug", "eDP-1" }, { "frame" } }, openLid),
        { "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "session start with the lid closed, docked: the panel never on",
        seq({ { "start", false, true }, { "plug", "eDP-1", "ASUS", "Dell" }, { "frame" } }),
        { "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "a reload with the lid closed, undocked: the panel stays off",
        seq(undocked, closeLid, { { "reload" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "a reload with the lid closed, docked: the panel stays off",
        seq(docked, closeLid, { { "reload" }, { "frame" } }),
        { "eDP-1 on", "eDP-1 off", "eDP-1 off" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "after a reload with the lid closed the new binds follow the lid: open, the panel on",
        seq(undocked, closeLid, { { "reload" }, { "frame" } }, openLid),
        { "eDP-1 on", "eDP-1 off", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "lid closed on battery: the lock starts, then the panel goes off",
        seq(undocked, battery, closeLid),
        { "eDP-1 on", "lock", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed on AC: no lock",
        seq(undocked, { { "ac", "1" } }, closeLid),
        { "eDP-1 on", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed on battery with no lidLock: no lock",
        seq({ { "start", false, false, true }, { "plug", "eDP-1" }, { "frame" } }, battery, closeLid),
        { "eDP-1 on", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed with the AC file missing: counted as battery, the lock starts",
        seq(undocked, { { "ac", "missing" } }, closeLid),
        { "eDP-1 on", "lock", "eDP-1 off" },
        "FALLBACK",
        "FALLBACK=11 (11)",
    },
    {
        "lid closed on battery, then opened: one lock, at the close",
        seq(undocked, battery, closeLid, openLid),
        { "eDP-1 on", "lock", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
    {
        "lid closed on battery with the externals on: the lock starts, the panel already off",
        seq(docked, battery, closeLid),
        { "eDP-1 on", "eDP-1 off", "lock" },
        "ASUS Dell",
        "ASUS=1 (1), Dell=6 (6)",
    },
    {
        "lid opened on battery after closing on AC: no lock",
        seq(undocked, closeLid, battery, openLid),
        { "eDP-1 on", "eDP-1 off", "eDP-1 on" },
        "eDP-1",
        "eDP-1=1 (1)",
    },
}

local failed = 0
for _, case in ipairs(cases) do
    local name, script, wantCalls, wantOn, wantShown = case[1], case[2], case[3], case[4], case[5]
    local ok, err = pcall(function()
        for _, step in ipairs(script) do
            steps[step[1]](table.unpack(step, 2))
        end
    end)
    local gotCalls = table.concat(calls or {}, ", ")
    local got, want
    if not ok then
        got = "error: " .. tostring(err)
    else
        got = gotCalls .. " | " .. on() .. (wantShown and (" | " .. shown()) or "")
    end
    want = table.concat(wantCalls, ", ") .. " | " .. wantOn .. (wantShown and (" | " .. wantShown) or "")
    if got == want then
        print("ok   " .. name)
    else
        print("FAIL " .. name)
        print("     want " .. want)
        print("     got  " .. got)
        failed = 1
    end
end

-- The rule the panel comes on with when it takes over: host.lua's (scale 2,
-- 1728x1080 logical on the 3456x2160 panel), with only `disabled` changed.
do
    local ok, err = pcall(function()
        for _, step in ipairs(after(docked, { { "unplug", "ASUS", "Dell" }, { "frame" } })) do
            steps[step[1]](table.unpack(step, 2))
        end
    end)
    local rule = ok and find(INTERNAL).rule or {}
    local got = ok
            and string.format(
                "%s %s %s scale %s cm %s",
                tostring(rule.disabled),
                rule.mode,
                rule.position,
                rule.scale,
                rule.cm
            )
        or ("error: " .. tostring(err))
    local want = "false preferred auto scale 2 cm srgb"
    if got == want then
        print("ok   the panel takes over with host.lua's rule: scale 2, preferred mode, sRGB")
    else
        print("FAIL the panel takes over with host.lua's rule: scale 2, preferred mode, sRGB")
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
check("wanted: only the panel, the lid closed", false, M.wanted({ { name = "eDP-1", enabled = true } }, "eDP-1", true))
check("lidClosed: logind says true", true, M.lidClosed("echo 'b true'"))
check("lidClosed: logind says false", false, M.lidClosed("echo 'b false'"))
check("lidClosed: no answer is open", false, M.lidClosed("exit 1"))
do
    local function onBattery(text)
        os.remove(AC_FILE)
        if text then
            local f = assert(io.open(AC_FILE, "w"))
            f:write(text)
            f:close()
        end
        return M.onBattery(AC_FILE)
    end
    check("onBattery: online reads 1", false, onBattery("1\n"))
    check("onBattery: online reads 0", true, onBattery("0\n"))
    check("onBattery: an empty file is battery", true, onBattery(""))
    check("onBattery: no file is battery", true, onBattery(nil))
    os.remove(AC_FILE)
end

-- kvm.lua's dark() and its sysfs reader on their own.
local K = dofile(kvmLua)
local function drmOf(t)
    return function(name)
        local v = t[name]
        if v then
            return v[1], v[2]
        end
    end
end
local listed = {
    { name = "DP-1", description = "Maker Model 1 SERIAL", enabled = true },
    { name = "DP-2", description = "Maker Model 2 SERIAL", enabled = true },
    { name = "DP-3", description = "Maker Model 3 SERIAL", enabled = false },
}
local selectors = { "desc:Maker Model 1", "desc: Maker Model 2 ", "desc:Maker Model 3", "desc:Not Listed", "DP-1" }
check(
    "dark: lit or not connected is not dark; no CRTC, or off in Hyprland, is",
    "desc: Maker Model 2 ,desc:Maker Model 3",
    table.concat(
        K.dark(
            listed,
            selectors,
            drmOf({
                ["DP-1"] = { "connected", "enabled" },
                ["DP-2"] = { "connected", "disabled" },
                ["DP-3"] = { "connected", "disabled" },
            })
        ),
        ","
    )
)
check(
    "dark: a connector DRM does not report connected is never dark",
    "",
    table.concat(K.dark(listed, selectors, drmOf({ ["DP-2"] = { "disconnected", "disabled" } })), ",")
)
check(
    "dark: by connector name too",
    "DP-1",
    table.concat(K.dark(listed, { "DP-1" }, drmOf({ ["DP-1"] = { "connected", "disabled" } })), ",")
)
do
    local root = (os.getenv("TMPDIR") or "/tmp") .. "/hypr-internal-drm"
    os.execute("rm -rf '" .. root .. "' && mkdir -p '" .. root .. "/card1-DP-2'")
    local function put(path, text)
        local f = assert(io.open(root .. "/" .. path, "w"))
        f:write(text)
        f:close()
    end
    put("card1-DP-2/status", "connected\n")
    put("card1-DP-2/enabled", "disabled\n")
    local status, enabled = K.drm("DP-2", root)
    check("drm: status and enabled from card1-DP-2", "connected disabled", tostring(status) .. " " .. tostring(enabled))
    check("drm: no such connector", "nil", tostring((K.drm("DP-9", root))))
    os.execute("rm -rf '" .. root .. "'")
end

os.exit(failed)
