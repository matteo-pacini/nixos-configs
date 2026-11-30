# desk-kvm: what the KVM switch's USB hub coming and going does to the
# monitors behind it (custom.desk.kvm; README.md, "KVM switch"). Hyprland's
# config decides, in hypr/kvm.lua's `desk_kvm` functions; this calls them
# over `hyprctl eval`, waits between them, and checks the hub is there.
#
#   desk-kvm away  VENDOR:PRODUCT PORT  the hub is gone: the monitors off
#   desk-kvm back  VENDOR:PRODUCT PORT  the hub is here: after 3 s the
#       monitors on, 3 s later any left dark turned off, and on again 1 s later
#   desk-kvm start VENDOR:PRODUCT PORT  the session has started: 7 s later,
#       as `back` without its first wait with the hub there, else as `away`
#
# With DESK_KVM_REPROBE set (a system unit's name, desk-typec-reprobe.service:
# custom.desk.kvm.typecReprobe), `back` and `start` start that unit between
# back() and the dark monitors' toggle, and wait for it: it rebinds a Type-C
# controller whose port has DP and hot-plug high while its connector is
# disconnected (desk-typec-reprobe.sh). A failure is logged and ignored.
#
# PORT is the hub's USB device name (`5-1`). A missing Hyprland is logged and
# ends it with 0. A running Hyprland without `desk_kvm` loaded its config
# before kvm.lua was in it (activation never reloads Hyprland, README.md,
# "Activation"): desk-kvm reloads it once and calls the function again; if
# `desk_kvm` is still nil it logs so and exits 1.

usage() {
  echo "usage: desk-kvm away|back|start VENDOR:PRODUCT PORT" >&2
  exit 2
}
[ $# = 3 ] || usage
action=$1 hub=$2 port=$3
device=${DESK_KVM_SYSFS:-/sys}/bus/usb/devices/$port

present() {
  [ "$(cat "$device/idVendor" 2>/dev/null):$(cat "$device/idProduct" 2>/dev/null)" = "$hub" ]
}

# Set once this run has reloaded Hyprland: one reload per run at most.
reloaded=

# The session's Hyprland: UWSM puts HYPRLAND_INSTANCE_SIGNATURE in the user
# manager's environment, which systemd reads at every ExecStart and ExecStop.
# `hyprctl reload` runs the whole config before it answers (Hyprland 0.57,
# reloadRequest in src/ipc/s1/Commands.cpp), so `desk_kvm` is there for the
# call right after it. The global's absence is told by Lua 5.5's message for
# indexing it. The reload's config errors are logged before the next eval,
# which empties Hyprland's list of them (CConfigManager::eval).
lua() {
  local out
  if out=$(hyprctl eval "$1" 2>&1) && [ "$out" = ok ]; then
    echo "desk-kvm: $1"
    return 0
  fi
  echo "desk-kvm: $1: $out"
  [[ $out == *"(global 'desk_kvm')"* ]] || return 1
  if [ -n "$reloaded" ]; then
    echo "desk-kvm: desk_kvm is still not loaded after a reload"
    exit 1
  fi
  reloaded=1
  echo "desk-kvm: desk_kvm is not loaded: hyprctl reload"
  if ! out=$(hyprctl reload 2>&1); then
    echo "desk-kvm: hyprctl reload: $out"
    return 1
  fi
  out=$(hyprctl configerrors 2>&1) || true
  [ -z "$out" ] || echo "desk-kvm: hyprctl configerrors: $out"
  lua "$1"
}

reprobe() {
  local out
  [ -n "${DESK_KVM_REPROBE:-}" ] || return 0
  if out=$(systemctl start --no-ask-password "$DESK_KVM_REPROBE" 2>&1); then
    echo "desk-kvm: $DESK_KVM_REPROBE ran"
  else
    echo "desk-kvm: systemctl start $DESK_KVM_REPROBE: $out"
  fi
}

recover() {
  lua 'desk_kvm.back()' || return 0
  sleep 3
  if ! present; then
    echo "desk-kvm: the hub went again"
    return 0
  fi
  reprobe
  lua 'desk_kvm.off()' || return 0
  sleep 1
  # off() turned nothing off if the hub has gone since: away() empties its
  # list, so this turns nothing on.
  lua 'desk_kvm.on()' || true
}

case $action in
away)
  # The unit's stop runs this, also at logout or a restart while the hub
  # is plugged in.
  if present; then
    echo "desk-kvm: the hub is here, nothing to do"
  else
    lua 'desk_kvm.away()' || true
  fi
  ;;
back)
  sleep 3
  if present; then
    recover
  else
    echo "desk-kvm: the hub went again"
  fi
  ;;
start)
  sleep 7
  if present; then
    recover
  else
    lua 'desk_kvm.away()' || true
  fi
  ;;
*) usage ;;
esac
exit 0
