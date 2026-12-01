# desk-greeter-shell: the login screen inside desk-greeter's Hyprland, which
# starts it once (hyprland.lua). Runs greeter.qml, which writes `launched` to
# $DESK_GREETER_STATUS once greetd has taken the session, then exits; when
# Quickshell exits, however it exits, this ends Hyprland, so desk-greeter
# decides what comes next from that file.
#
# Quickshell does not exit when its config fails to load: it logs the error
# and waits for a reload, with nothing on screen. So the screen has 20 s to
# answer `ready` over IPC (a monitor and greetd's socket); otherwise it is
# killed, and desk-greeter starts the text greeter.
#
# The Nix wrapper sets, before this text:
#   qml        greeter.qml in the shell's tree in the store
#   qs_config  XDG_CONFIG_HOME for Quickshell: desk/theme.json
#   kvm        desk-kvm, or empty without a KVM switch
#   kvm_hub    "VENDOR:PRODUCT PORT" of its hub, or empty
# and the environment from desk-greeter: DESK_GREETER_STATUS,
# DESK_GREETER_SYSFS (tests only: sysfs's root, default /sys), and
# Hyprland's HYPRLAND_INSTANCE_SIGNATURE and WAYLAND_DISPLAY.

log() { # message, priority (default info)
  echo "desk-greeter-shell: $1" | systemd-cat -t desk-greeter -p "${2:-info}"
}

finish() {
  [ -z "${watcher:-}" ] || kill "$watcher" 2>/dev/null
  timeout 5 hyprctl dispatch 'hl.dsp.exit()' >/dev/null 2>&1 ||
    log "hyprctl dispatch exit failed" warning
  exit 0
}

XDG_CONFIG_HOME=$qs_config systemd-cat -t desk-greeter-qs qs -n -p "$qml" &
qs_pid=$!

ready=
for _ in $(seq 40); do
  kill -0 "$qs_pid" 2>/dev/null || break
  answer=$(timeout 2 qs ipc --pid "$qs_pid" call greeter ready 2>/dev/null) || answer=
  if [ "$answer" = ready ]; then
    ready=1
    break
  fi
  sleep 0.5
done
if [ -z "$ready" ]; then
  log "the login screen did not answer ready within 20 s (last: ${answer:-nothing})" err
  kill "$qs_pid" 2>/dev/null
  echo "not ready" >"$DESK_GREETER_STATUS"
  finish
fi
log "the login screen is ready"

# The KVM switch's hub, every 2 s: desk-kvm calls kvm.lua's desk_kvm as in
# the session. Its `back` waits 12 s before turning the monitors on.
watcher=
sysfs=${DESK_GREETER_SYSFS:-/sys}
if [ -n "$kvm" ]; then
  read -r hub port <<<"$kvm_hub"
  device=$sysfs/bus/usb/devices/$port
  (
    present() {
      [ "$(cat "$device/idVendor" 2>/dev/null):$(cat "$device/idProduct" 2>/dev/null)" = "$hub" ]
    }
    was=$(present && echo here || echo away)
    while sleep 2; do
      now=$(present && echo here || echo away)
      [ "$now" = "$was" ] && continue
      was=$now
      if [ "$now" = here ]; then
        "$kvm" back "$hub" "$port" | systemd-cat -t desk-greeter &
      else
        "$kvm" away "$hub" "$port" | systemd-cat -t desk-greeter &
      fi
    done
  ) &
  watcher=$!
fi

rc=0
wait "$qs_pid" || rc=$?
if [ "$(cat "$DESK_GREETER_STATUS" 2>/dev/null)" != launched ]; then
  echo "quickshell exit $rc" >"$DESK_GREETER_STATUS"
  log "the login screen exited with $rc, no session set" err
fi
finish
