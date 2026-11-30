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
# PORT is the hub's USB device name (`5-1`). It never fails: a missing
# Hyprland or a config without kvm.lua is logged and ends it.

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

# The session's Hyprland: UWSM puts HYPRLAND_INSTANCE_SIGNATURE in the user
# manager's environment, which systemd reads at every ExecStart and ExecStop.
lua() {
  local out
  if ! out=$(hyprctl eval "$1" 2>&1) || [ "$out" != ok ]; then
    echo "desk-kvm: $1: $out"
    return 1
  fi
  echo "desk-kvm: $1"
}

recover() {
  lua 'desk_kvm.back()' || return 0
  sleep 3
  if ! present; then
    echo "desk-kvm: the hub went again"
    return 0
  fi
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
