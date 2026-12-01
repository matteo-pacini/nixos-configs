# desk-greeter: greetd's greeter on the desk hosts (default.nix beside this
# file). Runs the login screen in a Hyprland of its own, and the text greeter
# when that does not end in a session.
#
# The Nix wrapper sets, before this text:
#   hyprland     the Hyprland executable
#   hypr_config  the login screen's Hyprland config (hyprland.lua and the
#                user/hypr files it requires)
#   host_data    a directory with desk/hypr/host.lua, the desk user's
#                generated one less lidLock, for monitors.lua (as
#                XDG_DATA_HOME)
#   shell        desk-greeter-shell, which Hyprland starts
#   kvm_hub      "VENDOR:PRODUCT PORT" of the KVM switch's hub, or empty
#   fallback     the text greeter's command line, an array
# DESK_GREETER_SYSFS, for the tests only, replaces sysfs's root (/sys).
#
# greetd starts the session it was given once this exits, and ends greetd
# itself if this exits without one (greetd's check_children: "greeter exited
# without creating a session"), with nothing left on VT 1. So this exits
# only after the login screen has written `launched`, or when signalled
# (greetd terminates its greeter 5 s after a session is set, and at its
# stop); anything else ends in the text greeter, with this process's own
# terminal (VT 1), which greetd set up.

log() { # message, priority (default info)
  echo "desk-greeter: $1" | systemd-cat -t desk-greeter -p "${2:-info}"
}

fall_back() {
  log "$1; starting the text greeter" warning
  exec "${fallback[@]}"
}

rt=${XDG_RUNTIME_DIR:-}
[ -n "$rt" ] && [ -d "$rt" ] && [ -w "$rt" ] || fall_back "no usable XDG_RUNTIME_DIR"
work=$rt/desk-greeter
rm -rf "$work"
mkdir -p "$work/cache" "$work/state" || fall_back "cannot create $work"
status=$work/status

# kvm.lua reads this file when the config loads: with the KVM switch away at
# the start, the monitors behind it start off and the built-in panel takes
# over (internal.lua). desk-greeter-shell follows the hub from then on.
if [ -n "$kvm_hub" ]; then
  read -r hub port <<<"$kvm_hub"
  device=${DESK_GREETER_SYSFS:-/sys}/bus/usb/devices/$port
  if [ "$(cat "$device/idVendor" 2>/dev/null):$(cat "$device/idProduct" 2>/dev/null)" = "$hub" ]; then
    rm -f "$rt/desk-kvm-away"
  else
    : >"$rt/desk-kvm-away"
  fi
fi

pid=
stop() {
  [ -z "$pid" ] || kill "$pid" 2>/dev/null
  exit 0
}
trap stop TERM INT HUP

# systemd-cat execs Hyprland with its output in the journal, keeping VT 1
# clear for the text greeter.
XDG_DATA_HOME=$host_data XDG_CACHE_HOME=$work/cache XDG_STATE_HOME=$work/state \
  DESK_GREETER_SHELL=$shell DESK_GREETER_STATUS=$status \
  systemd-cat -t desk-greeter-hyprland "$hyprland" -c "$hypr_config/hyprland.lua" &
pid=$!
rc=0
wait "$pid" || rc=$?
pid=

if [ "$(cat "$status" 2>/dev/null)" = launched ]; then
  log "session set; exiting for greetd to start it"
  exit 0
fi
fall_back "the login screen ended without a session (Hyprland exit $rc, $(cat "$status" 2>/dev/null || echo 'no status'))"
