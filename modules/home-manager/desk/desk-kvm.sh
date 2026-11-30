# desk-kvm: what the KVM switch's USB hub coming and going does to the
# monitors behind it (custom.desk.kvm; README.md, "KVM switch"). Hyprland's
# config decides, in hypr/kvm.lua's `desk_kvm` functions; this calls them
# over `hyprctl eval`, waits between them, and checks the hub is there.
#
#   desk-kvm away  VENDOR:PRODUCT PORT  the hub is gone: the monitors off
#   desk-kvm back  VENDOR:PRODUCT PORT  the hub is here: after 12 s the
#       monitors on, 3 s later any left dark turned off, and on again 1 s later
#   desk-kvm start VENDOR:PRODUCT PORT  the session has started: with the
#       hub there, (re)starts the hub's desk-kvm@ instance, whose `back` does
#       the rest; else 7 s later the same with the hub there by then, else
#       as `away`
#
# `back` waits 12 s, not less: once, a switch back for 10 s lit the monitors,
# taking them away again was followed by a DPTX link fault on the Dell's
# port, its next return brought no hot-plug, and Hyprland hung in back()
# (README.md, "KVM switch"). The unit `BindsTo` the hub, so a hub gone in that
# wait stops it: `away` runs and this `back` is killed, and the monitors stay
# off. `back` also waits another 12 s when away() ran less than 12 s ago (the
# mtime of kvm.lua's desk-kvm-away).
#
# `start` restarts desk-kvm@ rather than running `back` itself: the instance
# then runs while the hub stays, so its stop runs `away` when the hub goes.
# The hub's udev wants do not start it for a hub already there when the user
# manager starts: device_catchup() queues the start, and the default target's
# JOB_ISOLATE then queues a stop for every unit outside that target that is
# active or has a job, which cancels it (systemd 262, do_queue_default_job,
# transaction_add_isolate_jobs). A
# restart, not a start, so an instance left running from an earlier session
# runs `back` too; its stop finds the hub there and does nothing.
#
# $XDG_RUNTIME_DIR/desk-kvm-on exists from the end of a switch back until the
# next `back`, `start` or `away` begins: the
# monitors are meant to be on and desk-kvm is done with them.
# desk-typec-reprobe's watch rebinds a port whose connector stays connected
# with no CRTC only while it exists.
#
# With DESK_KVM_REPROBE set (a system unit's name, desk-typec-reprobe.service:
# custom.desk.kvm.typecReprobe), `back` starts that unit between
# back() and the dark monitors' toggle, and wait for it: it rebinds a Type-C
# controller whose port has DP and hot-plug high while its connector is
# disconnected (desk-typec-reprobe.sh). A failure is logged and ignored.
#
# The instance is named after the hub's sysfs path under /sys/devices, as
# systemd names a template in SYSTEMD_USER_WANTS (device_add_udev_wants).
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
sysfs=${DESK_KVM_SYSFS:-/sys}
device=$sysfs/bus/usb/devices/$port
debounce=12
marker=${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/desk-kvm-on}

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
# Every hyprctl gets 5 s: a dying session once left one hanging in the
# unit's stop until systemd's stop timeout failed the unit.
lua() {
  local out rc=0
  out=$(timeout 5 hyprctl eval "$1" 2>&1) || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = ok ]; then
    echo "desk-kvm: $1"
    return 0
  fi
  if [ "$rc" = 124 ]; then
    echo "desk-kvm: $1: Hyprland did not answer within 5 s"
    return 1
  fi
  echo "desk-kvm: $1: $out"
  [[ $out == *"(global 'desk_kvm')"* ]] || return 1
  if [ -n "$reloaded" ]; then
    echo "desk-kvm: desk_kvm is still not loaded after a reload"
    exit 1
  fi
  reloaded=1
  echo "desk-kvm: desk_kvm is not loaded: hyprctl reload"
  if ! out=$(timeout 5 hyprctl reload 2>&1); then
    echo "desk-kvm: hyprctl reload: $out"
    return 1
  fi
  out=$(timeout 5 hyprctl configerrors 2>&1) || true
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

# The hub's desk-kvm@ instance restarted, not waited for: a device unit the
# user manager has not seen yet holds the start job until it has.
bind() {
  local path unit out
  path=$(realpath "$device")
  path=/sys${path#"$(realpath "$sysfs")"}
  unit=$(systemd-escape --path --template=desk-kvm@.service "$path")
  if out=$(systemctl --user restart --no-block "$unit" 2>&1); then
    echo "desk-kvm: $unit restarted"
  else
    echo "desk-kvm: systemctl --user restart $unit: $out"
  fi
}

# Whether kvm.lua's away() ran less than $debounce s ago.
away_recent() {
  local t
  [ -n "${XDG_RUNTIME_DIR:-}" ] || return 1
  t=$(stat -c %Y "$XDG_RUNTIME_DIR/desk-kvm-away" 2>/dev/null) || return 1
  (($(date +%s) - t < debounce))
}

unmark() {
  [ -z "$marker" ] || rm -f "$marker"
}

# With the hub here: one more wait if away() was recent, then recover().
settled_recover() {
  if away_recent; then
    echo "desk-kvm: away() ran less than $debounce s ago: $debounce s more"
    sleep "$debounce"
    if ! present; then
      echo "desk-kvm: the hub went again"
      return 0
    fi
  fi
  recover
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
  if lua 'desk_kvm.on()' && [ -n "$marker" ] && present; then
    : >"$marker"
  fi
}

case $action in
away)
  # The unit's stop runs this, also at logout or a restart while the hub
  # is plugged in.
  if present; then
    echo "desk-kvm: the hub is here, nothing to do"
  else
    unmark
    lua 'desk_kvm.away()' || true
  fi
  ;;
back)
  unmark
  sleep "$debounce"
  if present; then
    settled_recover
  else
    echo "desk-kvm: the hub went again"
  fi
  ;;
start)
  unmark
  present || sleep 7
  if present; then
    bind
  else
    lua 'desk_kvm.away()' || true
  fi
  ;;
*) usage ;;
esac
exit 0
