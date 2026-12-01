-- This host's monitor rules and the workspaces bound to them come from the
-- generated host.lua (custom.desk.monitors), read-only under
-- ~/.local/share/desk like theme.lua and by absolute path for the same
-- reason (see hyprland.lua). pcall: the file is missing if that directory
-- is, and a host.lua that fails to run loads as an empty table; either way
-- every monitor gets its preferred mode. A host with a built-in panel names
-- it in host.lua's `internal`, and its lid switch in `lid`; internal.lua
-- turns it on and off, and with `lidLock` (the AC supply's `online` file)
-- locks when the lid closes on battery. A host with monitors behind a KVM switch lists them in
-- `kvm`; kvm.lua turns them off and on as the KVM goes and comes back.
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if ok and type(host) == "table" and type(host.monitors) == "function" then
    host.monitors()
    if type(host.kvm) == "table" then
        require("kvm").setup(host.kvm)
    end
    if type(host.internal) == "string" then
        require("internal").follow(
            host.internal,
            type(host.lid) == "string" and host.lid or nil,
            type(host.lidLock) == "string" and host.lidLock or nil
        )
    end
else
    hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })
end
