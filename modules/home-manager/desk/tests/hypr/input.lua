-- input.lua (user/hypr) under the Lua Hyprland embeds, with hl.config
-- recorded: the touchpad's natural_scroll each host.lua gives, and the
-- default without one. That Hyprland accepts the keys is hypr-config's part.
-- Run: lua input.lua <user/hypr directory> <BrightFalls' host.lua>
--        <NightSprings-NixOS' host.lua>
local inputLua = arg[1] .. "/input.lua"
local hosts = { BrightFalls = arg[2], ["NightSprings-NixOS"] = arg[3] }

-- Hyprland's require resolves an absolute path as a file; plain Lua's does
-- not. `host` is the host.lua it is to find, or nil for none.
local function run(host)
    local configs = {}
    hl = {
        config = function(t)
            configs[#configs + 1] = t
        end,
    }
    local realRequire = require
    require = function(name)
        if name:match("/desk/hypr/host%.lua$") then
            if not host then
                error("module not found: " .. name)
            end
            return dofile(host)
        end
        return realRequire(name)
    end
    dofile(inputLua)
    require = realRequire
    local touchpad = configs[1] and configs[1].input and configs[1].input.touchpad
    return #configs, touchpad and touchpad.natural_scroll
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

for _, case in ipairs({
    { "BrightFalls", hosts.BrightFalls, false },
    { "NightSprings-NixOS", hosts["NightSprings-NixOS"], true },
    { "no host.lua", nil, false },
}) do
    local calls, natural = run(case[2])
    check(case[1] .. ": one hl.config call", 1, calls)
    check(case[1] .. ": touchpad natural_scroll", case[3], natural)
end
os.exit(failed)
