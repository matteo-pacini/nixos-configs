#!/usr/bin/env bash
# Tests for desk-kvm.sh against a fake hyprctl, a fake sleep and a fake
# sysfs, run with errexit, nounset and pipefail as writeShellApplication
# runs it.
# Usage: run.sh <desk-kvm.sh>
#   (needs bash and coreutils on PATH)
#
# The fakes log every `hyprctl eval`, `hyprctl reload` and `sleep` to
# $FAKE/log, in order. hyprctl eval answers `ok`; it fails as with no
# Hyprland when $FAKE/no-hyprland exists, and as Hyprland 0.57 does with
# `desk_kvm` nil (a config loaded before kvm.lua was in it) when $FAKE/nil
# exists. hyprctl reload removes $FAKE/nil unless $FAKE/nil-after-reload
# exists (a config that still has no kvm.lua); hyprctl configerrors then
# prints that file, and is not logged. sleep takes the hub away after the Nth
# sleep when $FAKE/gone-after holds N.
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
case \$1 in eval | reload | configerrors) ;; *)
  echo "fake hyprctl: unexpected \$*" >&2
  exit 9
  ;;
esac
if [ -e "\$FAKE/no-hyprland" ]; then
  echo "HYPRLAND_INSTANCE_SIGNATURE not set! (is hyprland running?)"
  exit 1
fi
if [ "\$1" = configerrors ]; then
  cat "\$FAKE/nil-after-reload" 2>/dev/null || true
  exit 0
fi
if [ "\$1" = reload ]; then
  echo reload >>"\$FAKE/log"
  [ -e "\$FAKE/nil-after-reload" ] || rm -f "\$FAKE/nil"
  echo ok
  exit 0
fi
echo "eval \$2" >>"\$FAKE/log"
if [ -e "\$FAKE/nil" ]; then
  echo "error: [string \"return \$2;\"]:1: attempt to index a nil value (global 'desk_kvm')"
  exit 7
fi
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
cat >"$bin/systemctl" <<EOF
#!$BASH
set -euo pipefail
echo "systemctl \$*" >>"\$FAKE/log"
if [ -e "\$FAKE/systemctl-fails" ]; then
  echo "Unit not found."
  exit 5
fi
EOF
chmod +x "$bin/hyprctl" "$bin/sleep" "$bin/systemctl"
export PATH=$bin:$PATH

failed=0
# name, expected log ("|"-separated), arguments; set up the fakes first.
# $want_rc (default 0) is the expected exit code, and $want_out a string the
# output must contain.
check() {
  local name=$1 want=$2 got rc=0
  shift 2
  out=$(bash -euo pipefail "$script" "$@" 2>&1) || rc=$?
  got=$(paste -sd'|' "$fake/log" 2>/dev/null || true)
  if [ "$rc" = "${want_rc:-0}" ] && [ "$got" = "$want" ] && [[ $out == *"${want_out:-}"* ]]; then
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

setup none
touch "$fake/nil"
check "away, kvm.lua not loaded yet: one reload, away() once more" \
  "$away|reload|$away" away "${hub[@]}"
setup 05e3:0610
touch "$fake/nil"
check "back, kvm.lua not loaded yet: one reload, then back() on as usual" \
  "sleep 3|$back|reload|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
setup none
touch "$fake/nil"
echo "monitors.lua:3: an error" >"$fake/nil-after-reload"
want_rc=1 want_out="configerrors: monitors.lua:3: an error" check \
  "away, kvm.lua still not loaded after the reload: no second reload, exit 1" \
  "$away|reload|$away" away "${hub[@]}"
setup 05e3:0610
touch "$fake/nil"
echo "monitors.lua:3: an error" >"$fake/nil-after-reload"
want_rc=1 want_out="configerrors: monitors.lua:3: an error" check \
  "back, kvm.lua still not loaded after the reload: nothing more, exit 1" \
  "sleep 3|$back|reload|$back" back "${hub[@]}"

setup 05e3:0610
check "start with the hub: 7 s, then as back without its first wait" \
  "sleep 7|$back|sleep 3|$off|sleep 1|$on" start "${hub[@]}"
setup none
check "start without the hub: 7 s, then away" "sleep 7|$away" start "${hub[@]}"

# custom.desk.kvm.typecReprobe: the reprobe unit between back() and the
# toggle, at a switch back and at the session's start.
reprobe='systemctl start --no-ask-password desk-typec-reprobe.service'
export DESK_KVM_REPROBE=desk-typec-reprobe.service
setup 05e3:0610
check "back with the reprobe: back(), 3 s, the reprobe, then the toggle" \
  "sleep 3|$back|sleep 3|$reprobe|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
check "start with the reprobe: as back" \
  "sleep 7|$back|sleep 3|$reprobe|$off|sleep 1|$on" start "${hub[@]}"
setup 05e3:0610
touch "$fake/systemctl-fails"
want_out="systemctl start desk-typec-reprobe.service: Unit not found." check \
  "back, the reprobe unit failing: logged, the toggle still runs" \
  "sleep 3|$back|sleep 3|$reprobe|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
echo 2 >"$fake/gone-after"
check "back with the reprobe, the hub gone before it: no reprobe" "sleep 3|$back|sleep 3" back "${hub[@]}"
setup none
check "start with the reprobe, no hub: away, no reprobe" "sleep 7|$away" start "${hub[@]}"
unset DESK_KVM_REPROBE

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
