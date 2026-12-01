-- The command that starts the lock screen, the one quickshell/LockState.qml
-- runs, for the Super+L bind (bindings.lua) and the lid (internal.lua). They
-- run it directly so the lock starts even while the shell is down. The
-- fixed unit name makes systemd-run refuse a second lock.
local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
return "systemd-run --user --unit=desk-lock --collect --quiet qs -n -p " .. config .. "/quickshell/lock.qml"
