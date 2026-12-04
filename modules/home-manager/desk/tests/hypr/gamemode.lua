-- gamemode.lua (user/hypr) under the Lua Hyprland embeds, with hl recorded:
-- what a config load does with each gamemode.json, with BrightFalls'
-- host.lua (gaming) and NightSprings-NixOS' (not), and what
-- desk_game_mode.on() does. That Hyprland accepts the calls is
-- hypr-config's part.
-- Run: lua gamemode.lua <user/hypr directory> <BrightFalls' host.lua>
--        <NightSprings-NixOS' host.lua> <scratch directory>
local gamemodeLua = arg[1] .. "/gamemode.lua"
local hosts = { BrightFalls = arg[2], ["NightSprings-NixOS"] = arg[3] }
local runtime = arg[4]
local statePath = runtime .. "/desk/gamemode.json"

-- os.getenv is read by the file; XDG_RUNTIME_DIR points at the scratch one.
local realGetenv = os.getenv
os.getenv = function(name)
    if name == "XDG_RUNTIME_DIR" then
        return runtime
    end
    return realGetenv(name)
end

-- Loads gamemode.lua once with `host` and the state file holding `state`
-- (nil: no file); returns the calls it made, one string each.
local function run(host, state)
    os.remove(statePath)
    if state then
        local f = assert(io.open(statePath, "w"))
        f:write(state)
        f:close()
    end
    local calls = {}
    hl = {
        monitor = function(t)
            calls[#calls + 1] = "monitor " .. t.output .. " disabled=" .. tostring(t.disabled)
        end,
        config = function(t)
            calls[#calls + 1] = "config animations=" .. tostring(t.animations.enabled)
                .. " blur=" .. tostring(t.decoration.blur.enabled)
        end,
        notification = {
            create = function(t)
                calls[#calls + 1] = "notification " .. t.text
            end,
        },
    }
    desk_game_mode = nil
    local realRequire = require
    require = function(name)
        if name:match("/desk/hypr/host%.lua$") then
            return dofile(host)
        end
        return realRequire(name)
    end
    dofile(gamemodeLua)
    require = realRequire
    return table.concat(calls, "; ")
end

local failed = 0
local function check(name, want, got)
    if want == got then
        print("ok   " .. name)
    else
        print("FAIL " .. name .. ": want " .. tostring(want) .. ", got " .. tostring(got))
        failed = 1
    end
end

local on = "config animations=false blur=false"
local bf = hosts.BrightFalls
check("load, active: Game mode on", on,
    run(bf, '{"active": true, "since": 1764880000, "clients": 2, "pids": [11, 12]}\n'))
check("load, active, no spaces: Game mode on", on, run(bf, '{"active":true,"since":5}'))
check("load, inactive: nothing", "", run(bf, '{"active": false, "since": null, "clients": 0, "pids": []}\n'))
check("load, no file: nothing", "", run(bf, nil))
check("load, a broken file: nothing", "", run(bf, '{"act'))
run(bf, nil)
check("gaming: desk_game_mode defined", "table", type(desk_game_mode))
local calls = {}
hl.monitor = function(t) calls[#calls + 1] = "monitor " .. t.output .. " disabled=" .. tostring(t.disabled) end
hl.config = function(t)
    calls[#calls + 1] = "config animations=" .. tostring(t.animations.enabled)
        .. " blur=" .. tostring(t.decoration.blur.enabled)
end
hl.notification.create = function(t) calls[#calls + 1] = "notification " .. t.text end
desk_game_mode.on()
check("desk_game_mode.on(): animations and blur off, no monitor, no notification",
    "config animations=false blur=false", table.concat(calls, "; "))

local ns = hosts["NightSprings-NixOS"]
check("not gaming, active file: nothing", "", run(ns, '{"active": true, "since": 5}'))
check("not gaming: no desk_game_mode", "nil", type(desk_game_mode))
os.exit(failed)
