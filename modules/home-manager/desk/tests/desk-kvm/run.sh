#!/usr/bin/env bash
# Tests for desk-kvm.sh against a fake hyprctl, a fake sleep and a fake
# sysfs, run with errexit, nounset and pipefail as writeShellApplication
# runs it.
# Usage: run.sh <desk-kvm.sh>
#   (needs bash and coreutils on PATH)
#
# The fakes log every `hyprctl eval` and `sleep` to $FAKE/log, in order.
# hyprctl answers `ok`, or fails as with no Hyprland when $FAKE/no-hyprland
# exists. sleep takes the hub away after the Nth sleep when $FAKE/gone-after
# holds N.
set -euo pipefail

script=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fake=$work/fake bin=$work/bin
export FAKE=$fake DESK_KVM_SYSFS=$work/sys
hubdir=$DESK_KVM_SYSFS/bus/usb/devices/5-1
mkdir -p "$bin"

cat >"$bin/hyprctl" <<EOF
#!$BASH
set -euo pipefail
[ "\$1" = eval ] || { echo "fake hyprctl: unexpected \$*" >&2; exit 9; }
if [ -e "\$FAKE/no-hyprland" ]; then
  echo "HYPRLAND_INSTANCE_SIGNATURE not set! (is hyprland running?)"
  exit 1
fi
echo "eval \$2" >>"\$FAKE/log"
echo ok
EOF
cat >"$bin/sleep" <<EOF
#!$BASH
set -euo pipefail
echo "sleep \$1" >>"\$FAKE/log"
n=\$(grep -c '^sleep ' "\$FAKE/log")
if [ -e "\$FAKE/gone-after" ] && [ "\$(cat "\$FAKE/gone-after")" = "\$n" ]; then
  rm -rf "$hubdir"
fi
EOF
chmod +x "$bin/hyprctl" "$bin/sleep"
export PATH=$bin:$PATH

failed=0
# name, expected log ("|"-separated), arguments; set up the fakes first.
check() {
  local name=$1 want=$2 got rc=0
  shift 2
  out=$(bash -euo pipefail "$script" "$@" 2>&1) || rc=$?
  got=$(paste -sd'|' "$fake/log" 2>/dev/null || true)
  if [ "$rc" = 0 ] && [ "$got" = "$want" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "     want $want"
    echo "     got  $got (exit $rc)"
    sed 's/^/     /' <<<"$out"
    failed=1
  fi
}
# vendor:product at 5-1, or nothing for "none"
setup() {
  rm -rf "$fake" "$DESK_KVM_SYSFS"
  mkdir -p "$fake"
  if [ "$1" != none ]; then
    mkdir -p "$hubdir"
    echo "${1%:*}" >"$hubdir/idVendor"
    echo "${1#*:}" >"$hubdir/idProduct"
  fi
}
hub=(05e3:0610 5-1)
off='eval desk_kvm.off()' on='eval desk_kvm.on()' back='eval desk_kvm.back()' away='eval desk_kvm.away()'

setup none
check "away, the hub gone: the monitors off" "$away" away "${hub[@]}"
setup 05e3:0610
check "away with the hub still there (a stop at logout or a restart): nothing" "" away "${hub[@]}"
setup 04d8:eec5
check "away, another device at the hub's port: the hub is gone" "$away" away "${hub[@]}"
setup 05e3:0611
check "away, another product of the same vendor: the hub is gone" "$away" away "${hub[@]}"

setup 05e3:0610
check "back: 3 s, the monitors on, 3 s, the dark ones off once, 1 s, on once" \
  "sleep 3|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
echo 1 >"$fake/gone-after"
check "back, the hub gone again in the first wait: nothing" "sleep 3" back "${hub[@]}"
setup 05e3:0610
echo 2 >"$fake/gone-after"
check "back, the hub gone again before the dark ones: no toggle" "sleep 3|$back|sleep 3" back "${hub[@]}"
setup 05e3:0610
echo 3 >"$fake/gone-after"
check "back, the hub gone between off and on: on() still runs (and finds nothing)" \
  "sleep 3|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
touch "$fake/no-hyprland"
check "back with no Hyprland: logged, nothing more, exit 0" "sleep 3" back "${hub[@]}"

setup 05e3:0610
check "start with the hub: 7 s, then as back without its first wait" \
  "sleep 7|$back|sleep 3|$off|sleep 1|$on" start "${hub[@]}"
setup none
check "start without the hub: 7 s, then away" "sleep 7|$away" start "${hub[@]}"

rc=0
bash -euo pipefail "$script" back 05e3:0610 >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then echo "ok   too few arguments: usage, exit 2"; else
  echo "FAIL too few arguments: exit $rc"
  failed=1
fi
rc=0
bash -euo pipefail "$script" sideways 05e3:0610 5-1 >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then echo "ok   an unknown action: usage, exit 2"; else
  echo "FAIL an unknown action: exit $rc"
  failed=1
fi

exit "$failed"
