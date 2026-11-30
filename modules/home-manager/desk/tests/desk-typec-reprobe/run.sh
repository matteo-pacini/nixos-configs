#!/usr/bin/env bash
# Tests for desk-typec-reprobe.sh against a fake sysfs, device tree and tipd
# debugfs, and a fake sleep, run with errexit, nounset and pipefail as
# writeShellApplication runs it. Then, to show the checks can fail, the same
# cases against copies with the power guard or the rate limit taken out.
# Usage: run.sh <desk-typec-reprobe.sh>
#   (needs bash, coreutils, findutils, util-linux and jq on PATH)
#
# The fake machine: three Type-C controllers, each with a connector wired to
# a route of two display pipelines (route@0, @1, @2 of each) and to its own
# USB controller: 0-0038 (DP-1), 0-003a (DP-2) and 0-003f (DP-3). The fake
# sleep logs to $FAKE/log and then runs $FAKE/on-sleep, if there is one,
# with the number of sleeps so far.
#
# The desk user's Hyprland is one instance directory whose lock names pid
# 4242, a fake /proc giving that pid's comm, and a fake hyprctl that prints
# $FAKE/monitors.json for `-j monitors all`, or fails as an IPC that does
# not answer when $FAKE/hypr-dead exists. The fake setpriv logs its
# arguments and runs the command after `--`.
set -euo pipefail

script=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fake=$work/fake bin=$work/bin
export FAKE=$fake
export DESK_TYPEC_SYSFS=$work/sys DESK_TYPEC_DT=$work/dt
export DESK_TYPEC_DEBUGFS=$work/debug DESK_TYPEC_RUN=$work/run
# The KVM switch's hub at 5-1, and the desk user is whoever runs the tests.
export DESK_TYPEC_RUNUSER=$work/runuser DESK_TYPEC_HUB="05e3:0610 5-1"
export DESK_TYPEC_PROC=$work/proc
DESK_TYPEC_USER=$(id -un)
export DESK_TYPEC_USER
awayfile=$DESK_TYPEC_RUNUSER/$(id -u)/desk-kvm-away
marker=$DESK_TYPEC_RUNUSER/$(id -u)/desk-kvm-on
instance=$DESK_TYPEC_RUNUSER/$(id -u)/hypr/sig
sys=$DESK_TYPEC_SYSFS dt=$DESK_TYPEC_DT
mkdir -p "$bin"
cat >"$bin/sleep" <<EOF
#!$BASH
set -euo pipefail
echo "sleep \$1" >>"\$FAKE/log"
n=\$(grep -c '^sleep ' "\$FAKE/log")
if [ -e "\$FAKE/on-sleep" ]; then bash "\$FAKE/on-sleep" "\$n" "\$1"; fi
EOF
cat >"$bin/setpriv" <<EOF
#!$BASH
set -euo pipefail
echo "setpriv \$*" >>"\$FAKE/log"
while [ "\$1" != -- ]; do shift; done
shift
exec "\$@"
EOF
cat >"$bin/hyprctl" <<EOF
#!$BASH
set -euo pipefail
[ ! -e "\$FAKE/hypr-dead" ] || exit 1
[ "\$*" = "-j monitors all" ] || exit 9
[ "\$HYPRLAND_INSTANCE_SIGNATURE" = sig ] || exit 8
[ "\$XDG_RUNTIME_DIR" = "$DESK_TYPEC_RUNUSER/$(id -u)" ] || exit 8
cat "\$FAKE/monitors.json"
EOF
chmod +x "$bin/sleep" "$bin/setpriv" "$bin/hyprctl"
export PATH=$bin:$PATH

phandle() { printf "\\x00\\x00\\x00\\x$1" >"$2"; }

# The fake machine with every port's monitor connected, nothing held.
setup() {
  rm -rf "$fake" "$sys" "$dt" "$DESK_TYPEC_DEBUGFS" "$DESK_TYPEC_RUN"
  mkdir -p "$fake" "$sys/bus/i2c/drivers/tps6598x" "$sys/bus/i2c/devices"
  : >"$sys/bus/i2c/drivers/tps6598x/unbind"
  rm -rf "$DESK_TYPEC_RUNUSER" "$DESK_TYPEC_PROC"
  mkdir -p "$DESK_TYPEC_RUNUSER/$(id -u)"
  hyprland "$instance" 4242
  monitors DP-3 false true
  hub 05e3 0610
  : >"$sys/bus/i2c/drivers/tps6598x/bind"
  local i=0 n a ep
  for n in 0-0038 0-003a 0-003f; do
    a=${n#0-00}
    # The controller's connector: port@0 to its USB controller, port@3 to
    # the two pipelines' routes.
    local c=$dt/soc/i2c/usb-pd@$a/connector/ports
    mkdir -p "$c/port@0/endpoint" "$c/port@3/endpoint@0" "$c/port@3/endpoint@1"
    phandle "1$i" "$c/port@0/endpoint/phandle"
    phandle "2$i" "$c/port@0/endpoint/remote-endpoint"
    phandle "3$i" "$c/port@3/endpoint@0/phandle"
    phandle "4$i" "$c/port@3/endpoint@0/remote-endpoint"
    phandle "5$i" "$c/port@3/endpoint@1/phandle"
    phandle "6$i" "$c/port@3/endpoint@1/remote-endpoint"
    ep=$dt/soc/usb@$a/ports/port@0/endpoint
    mkdir -p "$ep"
    phandle "2$i" "$ep/phandle"
    phandle "1$i" "$ep/remote-endpoint"
    for p in 0 1; do
      ep=$dt/soc/dcp@$p/typec-routes/route@$i/port/endpoint
      mkdir -p "$ep"
      printf "\\x00\\x00\\x00\\x0$i" >"$dt/soc/dcp@$p/typec-routes/route@$i/reg"
      phandle "$((4 + 2 * p))$i" "$ep/phandle"
      phandle "$((3 + 2 * p))$i" "$ep/remote-endpoint"
    done
    local dev=$sys/devices/platform/soc/i2c/$n
    mkdir -p "$dev/power_supply/tps6598x-source-psy-$n" "$dev/typec/port$i/port$i-partner"
    ln -s "$dt/soc/i2c/usb-pd@$a" "$dev/of_node"
    echo 0 >"$dev/power_supply/tps6598x-source-psy-$n/online"
    ln -s "$dev" "$sys/bus/i2c/drivers/tps6598x/$n"
    ln -s "$dev" "$sys/bus/i2c/devices/$n"
    local usb=$sys/devices/platform/soc/$a.usb
    mkdir -p "$usb/xhci/usb$((i + 1))/$((i + 1))-0:1.0"
    ln -s "$dt/soc/usb@$a" "$usb/of_node"
    mkdir -p "$sys/class/drm/card1-DP-$((i + 1))"
    echo connected >"$sys/class/drm/card1-DP-$((i + 1))/status"
    echo enabled >"$sys/class/drm/card1-DP-$((i + 1))/enabled"
    head -c 128 /dev/zero >"$sys/class/drm/card1-DP-$((i + 1))/edid"
    mkdir -p "$DESK_TYPEC_DEBUGFS/usb/tipd/$n"
    regs "$n" 0x0000c513
    i=$((i + 1))
  done
}
# regs <controller> <data status>
regs() {
  local f=$DESK_TYPEC_DEBUGFS/usb/tipd/$1/regs v=$(($2))
  head -c $((0x5f)) /dev/zero >"$f"
  printf "\\x$(printf %02x $((v & 255)))\\x$(printf %02x $((v >> 8 & 255)))\\x$(printf %02x $((v >> 16 & 255)))\\x$(printf %02x $((v >> 24 & 255)))" >>"$f"
}
status() { echo "$2" >"$sys/class/drm/card1-$1/status"; }
# hyprland <instance dir> <pid>: a running Hyprland there.
hyprland() {
  mkdir -p "$1" "$DESK_TYPEC_PROC/$2"
  : >"$1/.socket.sock"
  printf '%s\nwayland-1\n' "$2" >"$1/hyprland.lock"
  echo .Hyprland-wrapp >"$DESK_TYPEC_PROC/$2/comm"
}
# monitors <name> <disabled> <dpmsStatus>: Hyprland's list, DP-1 on and that
# monitor as given.
monitors() {
  printf '[{"name":"DP-1","disabled":false,"dpmsStatus":true,"activeWorkspace":{"name":"DP-3"}},{"name":"%s","disabled":%s,"dpmsStatus":%s}]\n' \
    "$1" "$2" "$3" >"$fake/monitors.json"
}
# hub <vendor> <product>: that device at 5-1; hub none: nothing there.
hub() {
  rm -rf "$sys/bus/usb/devices/5-1"
  [ "$1" = none ] && return 0
  mkdir -p "$sys/bus/usb/devices/5-1"
  echo "$1" >"$sys/bus/usb/devices/5-1/idVendor"
  echo "$2" >"$sys/bus/usb/devices/5-1/idProduct"
}
# The bind brings the connector up, as the kernel does on the real machine.
lights() {
  cat >"$fake/on-sleep" <<EOF
grep -qx $1 "$sys/bus/i2c/drivers/tps6598x/bind" && echo connected >"$sys/class/drm/card1-$2/status"
true
EOF
}

failed=0 out=
reprobe() { out=$(bash -euo pipefail "$script" "$@" 2>&1) || true; }
unbinds() { grep -c ': unbind (' <<<"$out" || true; }
ok() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  sed 's/^/     /' <<<"$out"
  failed=1
}
# expect <name> <unbind count> [text the output must contain]
expect() {
  if [ "$(unbinds)" = "$2" ] && [[ $out == *"${3:-}"* ]]; then ok "$1"; else fail "$1"; fi
}

# Each case returns non-zero when its claim fails, so the mutants below can
# be run through the same cases.
case_held() {
  setup
  status DP-3 disconnected
  lights 0-003f DP-3
  reprobe
  [ "$(unbinds)" = 1 ] &&
    [ "$(cat "$sys/bus/i2c/drivers/tps6598x/unbind")" = 0-003f ] &&
    [ "$(cat "$sys/bus/i2c/drivers/tps6598x/bind")" = 0-003f ] &&
    [ "$(paste -sd'|' "$fake/log")" = "sleep 3|sleep 2|sleep 1" ] &&
    [[ $out == *"0-003f: card1-DP-3 connected 1 s after the bind"* ]]
}
case_charger() {
  setup
  status DP-2 disconnected
  echo 1 >"$sys/bus/i2c/devices/0-003a/power_supply/tps6598x-source-psy-0-003a/online"
  reprobe
  [ "$(unbinds)" = 0 ] && [ ! -s "$sys/bus/i2c/drivers/tps6598x/unbind" ] &&
    [[ $out == *"skipped: power supply online 1"* ]]
}
case_rate() {
  setup
  status DP-3 disconnected
  reprobe
  reprobe
  [ "$(unbinds)" = 0 ] && [[ $out == *"0-003f: rebound "*" s ago, limit 120 s: nothing done"* ]]
}

# The KVM switched away with HPD held: the same port state as a held
# switch-back, and never rebound.
case_hub_absent() {
  setup
  status DP-3 disconnected
  hub none
  reprobe
  [ "$(unbinds)" = 0 ] && [ ! -s "$sys/bus/i2c/drivers/tps6598x/unbind" ] &&
    [[ $out == *"KVM away (the KVM's hub 05e3:0610 is not at 5-1): no port examined, nothing done"* ]]
}
case_away_file() {
  setup
  status DP-3 disconnected
  touch "$awayfile"
  reprobe
  [ "$(unbinds)" = 0 ] && [[ $out == *"desk-kvm-away exists): no port examined"* ]]
}

if case_held; then ok "HPD held, connector disconnected: one rebind, the connector up"; else fail "HPD held"; fi
if case_charger; then ok "the charger's port held: never touched"; else fail "the charger's port"; fi
if case_rate; then ok "a second pass within the rate limit: no second rebind"; else fail "rate limit"; fi
if case_hub_absent; then ok "the KVM's hub absent, HPD held: no rebind"; else fail "hub absent"; fi
if case_away_file; then ok "desk-kvm-away present, hub here, HPD held: no rebind"; else fail "away file"; fi

setup
status DP-3 disconnected
hub none
reprobe
hub 05e3 0610
reprobe
expect "the hub gone, then back with HPD still held: one rebind" 1 "0-003f: unbind (card1-DP-3 held)"

setup
status DP-3 disconnected
hub 05e3 0611
reprobe
expect "another device at the hub's port: away, no rebind" 0 "is not at 5-1"

setup
status DP-3 disconnected
DESK_TYPEC_HUB='' reprobe
expect "the hub not given: no rebind" 0 "not given): no port examined"

setup
status DP-3 disconnected
DESK_TYPEC_USER=desk-typec-no-such-user reprobe
expect "the desk user unknown: no rebind" 0 "no user desk-typec-no-such-user"

setup
status DP-3 disconnected
cat >"$fake/on-sleep" <<EOF
touch "$awayfile"
EOF
reprobe
expect "the switch going away during the 3 s check: no rebind" 0 \
  "0-003f: KVM away ($awayfile exists) during the check: nothing done"

setup
status DP-3 disconnected
reprobe
echo $(($(date +%s) - 121)) >"$DESK_TYPEC_RUN/0-003f"
reprobe
expect "past the rate limit: rebound again" 1

setup
status DP-3 disconnected
cat >"$fake/on-sleep" <<EOF
echo connected >"$sys/class/drm/card1-DP-3/status"
EOF
reprobe
expect "an HPD rise the driver saw (connected within 3 s): no rebind" 0 \
  "card1-DP-3 connected: it changed, a hot-plug the driver saw: nothing done"

setup
status DP-3 disconnected
regs 0-003f 0x00004513
reprobe
expect "HPD low (monitor really away): no rebind" 0 "DP 1 HPD 0: nothing done"

setup
status DP-3 disconnected
regs 0-003f 0x00000071
reprobe
expect "no DP on the port: no rebind" 0 "DP 0 HPD 0: nothing done"

setup
status DP-3 disconnected
rm -rf "$sys/devices/platform/soc/i2c/0-003f/typec/port2/port2-partner"
reprobe
expect "no partner: no rebind, debugfs not read" 0 "card1-DP-3 disconnected, no partner"

setup
status DP-3 disconnected
rm "$sys/bus/i2c/devices/0-003f/power_supply/tps6598x-source-psy-0-003f/online"
reprobe
expect "the power guard unreadable: skipped" 0 "skipped: power supply unreadable"

setup
status DP-3 disconnected
chmod 000 "$sys/bus/i2c/devices/0-003f/power_supply/tps6598x-source-psy-0-003f"
reprobe
chmod 755 "$sys/bus/i2c/devices/0-003f/power_supply/tps6598x-source-psy-0-003f"
# A builder running as root reads through mode 000; the case then proves
# nothing and is not claimed.
if [ "$(id -u)" != 0 ]; then
  expect "the power supply not readable: skipped" 0 "skipped: power supply unreadable"
fi

setup
status DP-3 disconnected
mkdir -p "$sys/devices/platform/soc/3f.usb/xhci/usb3/3-1"
reprobe
expect "a USB device behind the port (a KVM hub): skipped" 0 "skipped: USB device 3-1 behind it"

setup
status DP-3 disconnected
rm "$dt/soc/usb@3f/ports/port@0/endpoint/phandle"
reprobe
expect "the port's USB wiring unresolved: skipped" 0 "skipped: USB wiring unresolved"

setup
status DP-3 disconnected
rm "$DESK_TYPEC_DEBUGFS/usb/tipd/0-003f/regs"
reprobe
expect "debugfs unreadable: skipped" 0 "data status unreadable: nothing done"

setup
status DP-3 disconnected
rm -r "$sys/class/drm/card1-DP-3"
reprobe
expect "no mapping (3 ports, 2 DP connectors): nothing done" 0 \
  "no mapping from Type-C controllers to connectors: 3 Type-C ports but 2 DP connectors; nothing done"

setup
status DP-3 disconnected
# The second pipeline lists its routes with 0-003a and 0-003f swapped.
printf "\\x00\\x00\\x00\\x02" >"$dt/soc/dcp@1/typec-routes/route@1/reg"
printf "\\x00\\x00\\x00\\x01" >"$dt/soc/dcp@1/typec-routes/route@2/reg"
reprobe
expect "no mapping (the pipelines disagree on port order): nothing done" 0 \
  "the display pipelines list their ports differently"

setup
status DP-3 disconnected
rm "$dt/soc/i2c/usb-pd@3f/connector/ports/port@3/endpoint@0/phandle"
reprobe
expect "no mapping (a route's endpoint not found): nothing done" 0 "its remote endpoint is not in the device tree"

setup
status DP-3 disconnected
rm -rf "$sys/devices/platform/soc/i2c/0-0038/typec/port0/port0-partner"
reprobe
expect "no mapping (DP-1 connected, its port without a partner): nothing done" 0 \
  "card1-DP-1 is connected but 0-0038's port has no partner"

setup
mv "$sys/class/drm/card1-DP-2" "$sys/class/drm/card1-DP-4"
reprobe
expect "no mapping (DP connectors not numbered 1..3): nothing done" 0 "no connector card1-DP-2"

# watch: the first pass logs each port, an unchanged second pass logs
# nothing, a held port is rebound; the fake sleep ends it at the third wait.
setup
cat >"$fake/on-sleep" <<EOF
[ "\$(grep -c '^sleep 5' "$fake/log")" = 2 ] && echo disconnected >"$sys/class/drm/card1-DP-3/status"
if [ "\$(grep -c '^sleep 5' "$fake/log")" = 3 ]; then kill -TERM \$PPID; fi
true
EOF
reprobe watch
if [ "$(grep -c 'card1-DP-1 connected: nothing done' <<<"$out")" = 1 ] && [ "$(unbinds)" = 1 ]; then
  ok "watch: states logged once, then only changes; a held port rebound"
else
  fail "watch"
fi

# watch while away: logged once, no port read, ended at the third wait.
setup
status DP-3 disconnected
hub none
cat >"$fake/on-sleep" <<EOF
if [ "\$(grep -c '^sleep 5' "$fake/log")" = 3 ]; then kill -TERM \$PPID; fi
true
EOF
reprobe watch
if [ "$(grep -c 'KVM away' <<<"$out")" = 1 ] && [ "$(unbinds)" = 0 ] &&
  ! grep -q 'data status' <<<"$out"; then
  ok "watch while the KVM is away: logged once, no port examined, no rebind"
else
  fail "watch while away"
fi

# The widened trigger: DP-3 connected with no CRTC, desk-kvm done with a
# switch back, Hyprland answering with it on, HPD held on 0-003f.
dark() {
  setup
  echo disabled >"$sys/class/drm/card1-DP-3/enabled"
  touch "$marker"
}
# watch_dark <passes> [on-sleep line]: the watch for that many passes, the
# line run at every sleep; a bind of 0-003f gives DP-3 its CRTC back.
watch_dark() {
  cat >"$fake/on-sleep" <<EOF
n5=\$(grep -c '^sleep 5' "$fake/log")
if grep -qx 0-003f "$sys/bus/i2c/drivers/tps6598x/bind"; then
  echo enabled >"$sys/class/drm/card1-DP-3/enabled"
  head -c 128 /dev/zero >"$sys/class/drm/card1-DP-3/edid"
fi
${2:-}
if [ "\$n5" = $1 ]; then kill -TERM \$PPID; fi
true
EOF
  reprobe watch
}
case_dark() {
  dark
  watch_dark 4
  [ "$(unbinds)" = 1 ] && [[ $out == *"0-003f: unbind (card1-DP-3 dark)"* ]] &&
    [[ $out == *"card1-DP-3 connected, no CRTC; Hyprland has it on; data status 0x0000c513 DP 1 HPD 1; 4 passes in a row"* ]] &&
    [[ $out == *"0-003f: card1-DP-3 connected 1 s after the bind"* ]] &&
    grep -q "^setpriv --reuid=$(id -u) --regid=$(id -g) --clear-groups -- env" "$fake/log"
}
case_dark_short() {
  dark
  # Lit again at the third wait: three passes dark, then not.
  watch_dark 5 '[ "$n5" = 3 ] && echo enabled >'"$sys/class/drm/card1-DP-3/enabled"
  [ "$(unbinds)" = 0 ] && [[ $out == *"pass 3 of 4"* ]]
}
case_dark_unwanted() {
  dark
  rm "$marker"
  watch_dark 5
  [ "$(unbinds)" = 0 ] && [[ $out == *"card1-DP-3 connected, no CRTC; no desk-kvm-on: nothing done"* ]]
}
case_dark_hypr_off() {
  dark
  monitors DP-3 true true
  watch_dark 5
  [ "$(unbinds)" = 0 ] && [[ $out == *"Hyprland has DP-3 off (disabled, DPMS: true true)"* ]]
}
case_dark_hypr_dead() {
  dark
  touch "$fake/hypr-dead"
  watch_dark 5
  [ "$(unbinds)" = 0 ] && [[ $out == *"Hyprland did not answer within 2 s: nothing done"* ]]
}
case_dark_away() {
  dark
  touch "$awayfile"
  watch_dark 5
  [ "$(unbinds)" = 0 ]
}
case_dark_charger() {
  dark
  echo 1 >"$sys/bus/i2c/devices/0-003f/power_supply/tps6598x-source-psy-0-003f/online"
  watch_dark 5
  [ "$(unbinds)" = 0 ] && [[ $out == *"skipped: power supply online 1"* ]]
}

if case_dark; then ok "connected, no CRTC, wanted on, 4 passes: one rebind, the CRTC back"; else fail "dark"; fi
if case_dark_short; then ok "connected, no CRTC for 3 passes only: no rebind"; else fail "dark, not sustained"; fi
if case_dark_unwanted; then ok "connected, no CRTC, no desk-kvm-on: no rebind"; else fail "dark, no desk-kvm-on"; fi
if case_dark_hypr_off; then ok "connected, no CRTC, Hyprland has it disabled: no rebind"; else fail "dark, disabled in Hyprland"; fi
if case_dark_hypr_dead; then ok "connected, no CRTC, Hyprland's IPC not answering: no rebind"; else fail "dark, Hyprland dead"; fi
if case_dark_away; then ok "connected, no CRTC, desk-kvm-away there: no rebind"; else fail "dark, away"; fi
if case_dark_charger; then ok "connected, no CRTC on the charger's port: never touched"; else fail "dark, charger"; fi

dark
monitors DP-3 false false
watch_dark 5
expect "connected, no CRTC, DPMS off in Hyprland: no rebind" 0 "Hyprland has DP-3 off (disabled, DPMS: false false)"

dark
monitors DP-1 false true
watch_dark 5
expect "connected, no CRTC, Hyprland does not list it: no rebind" 0 "Hyprland does not list DP-3"

dark
mkdir -p "$sys/devices/platform/soc/3f.usb/xhci/usb3/3-1"
watch_dark 5
expect "connected, no CRTC, a USB device behind the port: skipped" 0 "skipped: USB device 3-1 behind it"

dark
regs 0-003f 0x00004513
watch_dark 5
expect "connected, no CRTC, HPD low: no rebind" 0 "DP 1 HPD 0: nothing done"

dark
hyprland "$DESK_TYPEC_RUNUSER/$(id -u)/hypr/other" 4343
watch_dark 5
expect "two running Hyprland instances: no rebind" 0 "2 running Hyprland instances, not 1"

dark
hyprland "$DESK_TYPEC_RUNUSER/$(id -u)/hypr/stale" 4343
echo bash >"$DESK_TYPEC_PROC/4343/comm"
watch_dark 4
expect "a stale instance directory (its pid not Hyprland) beside the live one: one rebind" 1 \
  "0-003f: unbind (card1-DP-3 dark)"

dark
watch_dark 7 '[ "$n5" = 3 ] && echo enabled >'"$sys/class/drm/card1-DP-3/enabled"'; [ "$n5" = 4 ] && echo disabled >'"$sys/class/drm/card1-DP-3/enabled"
expect "dark 3 passes, lit 1, dark 3 again: the count starts over, no rebind" 0

# No EDID: connected with a CRTC, Hyprland's monitor nameless.
dark
echo enabled >"$sys/class/drm/card1-DP-3/enabled"
: >"$sys/class/drm/card1-DP-3/edid"
watch_dark 4
expect "connected, no EDID, wanted on, 4 passes: one rebind, the EDID back" 1 \
  "card1-DP-3 connected, no EDID; Hyprland has it on; data status 0x0000c513 DP 1 HPD 1; 4 passes in a row"
expect "…lit after the bind" 1 "0-003f: card1-DP-3 connected 1 s after the bind"

dark
echo enabled >"$sys/class/drm/card1-DP-3/enabled"
: >"$sys/class/drm/card1-DP-3/edid"
rm "$marker"
watch_dark 5
expect "connected, no EDID, no desk-kvm-on (the switch away): no rebind" 0 \
  "card1-DP-3 connected, no EDID; no desk-kvm-on: nothing done"

dark
echo enabled >"$sys/class/drm/card1-DP-3/enabled"
: >"$sys/class/drm/card1-DP-3/edid"
watch_dark 5 '[ "$n5" = 2 ] && head -c 128 /dev/zero >'"$sys/class/drm/card1-DP-3/edid"
expect "connected, no EDID for 2 passes, then an EDID: no rebind" 0

dark
reprobe
expect "the one-pass service, connected and no CRTC: nothing done" 0 \
  "0-003f: card1-DP-3 connected, no CRTC: nothing done"

setup
reprobe sideways
expect "an unknown argument: usage" 0 "usage: desk-typec-reprobe [watch]"

# The key cases must fail without the power guard, the KVM gate and the
# rate limit.
original=$script
script=$work/no-guard.sh
sed 's/^power_guard() {$/power_guard() { return 0/' "$original" >"$script"
grep -q '^power_guard() { return 0' "$script"
if case_charger; then fail "without the power guard, the charger case still passes"; else
  ok "without the power guard: the charger case fails (its port rebound)"
fi
script=$work/no-gate.sh
sed 's/^kvm_here() {$/kvm_here() { return 0/' "$original" >"$script"
grep -q '^kvm_here() { return 0' "$script"
if case_hub_absent; then fail "without the KVM gate, the hub-absent case still passes"; else
  ok "without the KVM gate: the hub-absent case fails (its port rebound)"
fi
if case_away_file; then fail "without the KVM gate, the away-file case still passes"; else
  ok "without the KVM gate: the away-file case fails (its port rebound)"
fi
script=$work/no-guard-dark.sh
sed 's/^power_guard() {$/power_guard() { return 0/' "$original" >"$script"
if case_dark_charger; then fail "without the power guard, the dark charger case still passes"; else
  ok "without the power guard: the dark charger case fails (its port rebound)"
fi
script=$work/no-gate-dark.sh
sed 's/^kvm_here() {$/kvm_here() { uid=$(id -u "$user"); return 0/' "$original" >"$script"
grep -q '^kvm_here() { uid=' "$script"
if case_dark_away; then fail "without the KVM gate, the dark away case still passes"; else
  ok "without the KVM gate: the dark away case fails (its port rebound)"
fi
script=$work/no-desk-wants.sh
sed 's/^desk_wants() {$/desk_wants() { return 0/' "$original" >"$script"
grep -q '^desk_wants() { return 0' "$script"
if case_dark_unwanted; then fail "without desk-kvm-on, the no-desk-kvm-on case still passes"; else
  ok "without the desk-kvm-on check: the no-desk-kvm-on case fails (its port rebound)"
fi
script=$work/no-hypr-wants.sh
sed 's/^hypr_wants() {$/hypr_wants() { return 0/' "$original" >"$script"
grep -q '^hypr_wants() { return 0' "$script"
if case_dark_hypr_off; then fail "without the Hyprland check, the disabled case still passes"; else
  ok "without the Hyprland check: the disabled-in-Hyprland case fails (its port rebound)"
fi
if case_dark_hypr_dead; then fail "without the Hyprland check, the dead-IPC case still passes"; else
  ok "without the Hyprland check: the dead-IPC case fails (its port rebound)"
fi
script=$work/no-sustain.sh
sed 's/^dark_passes=4$/dark_passes=1/' "$original" >"$script"
grep -q '^dark_passes=1$' "$script"
if case_dark_short; then fail "without the 4 passes, the short case still passes"; else
  ok "without the 4 passes: the short case fails (its port rebound)"
fi
script=$work/no-limit.sh
sed 's/^interval=5 settle=3 limit=120$/interval=5 settle=3 limit=0/' "$original" >"$script"
grep -q 'limit=0$' "$script"
if case_rate; then fail "without the rate limit, the rate case still passes"; else
  ok "without the rate limit: the rate case fails (rebound twice)"
fi

exit "$failed"
