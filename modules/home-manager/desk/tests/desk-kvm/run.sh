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
# sleep when $FAKE/gone-after holds N. systemctl and systemd-escape are
# logged too; systemctl fails when $FAKE/systemctl-fails exists, and
# systemd-escape prints desk-kvm@hub.service.
#
# The clock is fake too: $FAKE/now holds the epoch `date +%s` prints, and
# each sleep adds its seconds. eval desk_kvm.away() and back() write and
# remove $XDG_RUNTIME_DIR/desk-kvm-away as kvm.lua does, with that clock's
# time as the file's mtime. timeout runs its command, or exits 124 as on a
# timeout when $FAKE/hang exists.
set -euo pipefail

script=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fake=$work/fake bin=$work/bin
export FAKE=$fake DESK_KVM_SYSFS=$work/sys XDG_RUNTIME_DIR=$work/runtime
hubdir=$DESK_KVM_SYSFS/bus/usb/devices/5-1
awayfile=$XDG_RUNTIME_DIR/desk-kvm-away marker=$XDG_RUNTIME_DIR/desk-kvm-on
mkdir -p "$bin"
realdate=$(command -v date)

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
case \$2 in
"desk_kvm.away()") touch -d "@\$(cat "\$FAKE/now")" "\$XDG_RUNTIME_DIR/desk-kvm-away" ;;
"desk_kvm.back()") rm -f "\$XDG_RUNTIME_DIR/desk-kvm-away" ;;
esac
echo ok
EOF
cat >"$bin/sleep" <<EOF
#!$BASH
set -euo pipefail
echo "sleep \$1" >>"\$FAKE/log"
echo \$((\$(cat "\$FAKE/now") + \$1)) >"\$FAKE/now"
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
cat >"$bin/systemd-escape" <<EOF
#!$BASH
set -euo pipefail
echo "systemd-escape \$*" >>"\$FAKE/log"
echo 'desk-kvm@hub.service'
EOF
cat >"$bin/date" <<EOF
#!$BASH
set -euo pipefail
if [ "\$*" = +%s ]; then cat "\$FAKE/now"; else exec $realdate "\$@"; fi
EOF
cat >"$bin/timeout" <<EOF
#!$BASH
set -euo pipefail
[ ! -e "\$FAKE/hang" ] || exit 124
shift
exec "\$@"
EOF
chmod +x "$bin/hyprctl" "$bin/sleep" "$bin/systemctl" "$bin/systemd-escape" "$bin/date" "$bin/timeout"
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
# vendor:product at 5-1, or nothing for "none"; as in sysfs, 5-1 links to the
# device under devices/ (NightSprings-NixOS' path).
# The clock starts at 1000, the last away() 600 s before.
devpath=devices/platform/soc/f02280000.usb/xhci-hcd.10.auto/usb5/5-1
setup() {
  rm -rf "$fake" "$DESK_KVM_SYSFS" "$XDG_RUNTIME_DIR"
  mkdir -p "$fake" "$XDG_RUNTIME_DIR"
  echo 1000 >"$fake/now"
  touch -d @400 "$awayfile"
  if [ "$1" != none ]; then
    mkdir -p "$DESK_KVM_SYSFS/$devpath" "${hubdir%/*}"
    ln -s "$DESK_KVM_SYSFS/$devpath" "$hubdir"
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
check "back: 12 s, the monitors on, 3 s, the dark ones off once, 1 s, on once" \
  "sleep 12|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
echo 1 >"$fake/gone-after"
check "back, the hub gone again in the first wait: nothing" "sleep 12" back "${hub[@]}"
setup 05e3:0610
echo 2 >"$fake/gone-after"
check "back, the hub gone again before the dark ones: no toggle" "sleep 12|$back|sleep 3" back "${hub[@]}"
setup 05e3:0610
echo 3 >"$fake/gone-after"
check "back, the hub gone between off and on: on() still runs (and finds nothing)" \
  "sleep 12|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
touch "$fake/no-hyprland"
check "back with no Hyprland: logged, nothing more, exit 0" "sleep 12" back "${hub[@]}"

setup none
touch "$fake/nil"
check "away, kvm.lua not loaded yet: one reload, away() once more" \
  "$away|reload|$away" away "${hub[@]}"
setup 05e3:0610
touch "$fake/nil"
check "back, kvm.lua not loaded yet: one reload, then back() on as usual" \
  "sleep 12|$back|reload|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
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
  "sleep 12|$back|reload|$back" back "${hub[@]}"

# A session started with the hub there: the user manager started no
# desk-kvm@ for it, so `start` restarts the instance and leaves back() to it.
escape="systemd-escape --path --template=desk-kvm@.service /sys/$devpath"
restart='systemctl --user restart --no-block desk-kvm@hub.service'
setup 05e3:0610
: >"$marker"
check "start with the hub: the hub's desk-kvm@ restarted at once, no back() of its own" \
  "$escape|$restart" start "${hub[@]}"
if [ ! -e "$marker" ]; then echo "ok   …a stale desk-kvm-on removed"; else
  echo "FAIL a stale desk-kvm-on left at start"
  failed=1
fi
: >"$fake/log"
check "…the instance's start (back): back() once" \
  "sleep 12|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
rm -rf "$hubdir"
: >"$fake/log"
check "…the hub gone, the instance's stop (away): away()" "$away" away "${hub[@]}"
if [ ! -e "$marker" ] && [ -e "$awayfile" ]; then echo "ok   …desk-kvm-on gone, desk-kvm-away there"; else
  echo "FAIL desk-kvm-on or desk-kvm-away after the instance's stop"
  failed=1
fi
setup 05e3:0610
touch "$fake/systemctl-fails"
want_out="systemctl --user restart desk-kvm@hub.service: Unit not found." check \
  "start with the hub, the restart failing: logged, exit 0" "$escape|$restart" start "${hub[@]}"
setup none
check "start without the hub: 7 s, then away" "sleep 7|$away" start "${hub[@]}"

# custom.desk.kvm.typecReprobe: the reprobe unit between back() and the
# toggle, at a switch back (and so at the session's start, through the
# instance's back).
reprobe='systemctl start --no-ask-password desk-typec-reprobe.service'
export DESK_KVM_REPROBE=desk-typec-reprobe.service
setup 05e3:0610
check "back with the reprobe: 12 s, back(), 3 s, the reprobe, then the toggle" \
  "sleep 12|$back|sleep 3|$reprobe|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
touch "$fake/systemctl-fails"
want_out="systemctl start desk-typec-reprobe.service: Unit not found." check \
  "back, the reprobe unit failing: logged, the toggle still runs" \
  "sleep 12|$back|sleep 3|$reprobe|$off|sleep 1|$on" back "${hub[@]}"
setup 05e3:0610
echo 2 >"$fake/gone-after"
check "back with the reprobe, the hub gone before it: no reprobe" "sleep 12|$back|sleep 3" back "${hub[@]}"
setup none
check "start with the reprobe, no hub: away, no reprobe" "sleep 7|$away" start "${hub[@]}"
unset DESK_KVM_REPROBE

# The debounce: back() only once the hub has stayed 12 s and away() is 12 s
# old; desk-kvm-on only once the toggle is done, and gone at the next away.
setup none
check "away: the monitors off" "$away" away "${hub[@]}"
mkdir -p "$hubdir"
echo 05e3 >"$hubdir/idVendor"
echo 0610 >"$hubdir/idProduct"
echo 1005 >"$fake/now"
: >"$fake/log"
check "away, then back 5 s later: 12 s with the monitors off, then one back()" \
  "sleep 12|$back|sleep 3|$off|sleep 1|$on" back "${hub[@]}"
if [ -e "$marker" ] && [ ! -e "$awayfile" ]; then echo "ok   …desk-kvm-on written, desk-kvm-away gone"; else
  echo "FAIL desk-kvm-on after a back"
  failed=1
fi
rm -rf "$hubdir"
: >"$fake/log"
check "…the hub gone: away()" "$away" away "${hub[@]}"
if [ ! -e "$marker" ] && [ -e "$awayfile" ]; then echo "ok   …desk-kvm-on gone, desk-kvm-away there"; else
  echo "FAIL desk-kvm-on after an away"
  failed=1
fi

setup 05e3:0610
touch -d @1005 "$awayfile"
echo 2 >"$fake/gone-after"
want_out="away() ran less than 12 s ago: 12 s more" check \
  "back, away() 7 s before its wait ends: 12 s more; the hub gone in them: no back()" \
  "sleep 12|sleep 12" back "${hub[@]}"
if [ ! -e "$marker" ]; then echo "ok   …and no desk-kvm-on"; else
  echo "FAIL desk-kvm-on without a back"
  failed=1
fi

# A flap: the hub back at 1000 right after an away(), gone in the 12 s. On the
# Mac the unit's stop kills this `back`; here it finds the hub gone.
setup 05e3:0610
touch -d @1000 "$awayfile"
echo 1 >"$fake/gone-after"
check "away, back, and away again within the 12 s: no back()" "sleep 12" back "${hub[@]}"
rm -f "$fake/log"
check "…then the unit's stop: away(), the monitors stay off" "$away" away "${hub[@]}"
if [ ! -e "$marker" ] && [ -e "$awayfile" ]; then echo "ok   …no desk-kvm-on, desk-kvm-away there"; else
  echo "FAIL the flap left desk-kvm-on or no desk-kvm-away"
  failed=1
fi

setup 05e3:0610
echo 2 >"$fake/gone-after"
check "back, the hub gone before the toggle: no desk-kvm-on" "sleep 12|$back|sleep 3" back "${hub[@]}"
if [ ! -e "$marker" ]; then echo "ok   …none written"; else
  echo "FAIL desk-kvm-on without the toggle"
  failed=1
fi
setup 05e3:0610
: >"$marker"
touch "$fake/no-hyprland"
check "back with no Hyprland: an old desk-kvm-on removed, none written" "sleep 12" back "${hub[@]}"
if [ ! -e "$marker" ]; then echo "ok   …none left"; else
  echo "FAIL desk-kvm-on left without Hyprland"
  failed=1
fi

setup none
touch "$fake/hang"
want_out="desk_kvm.away(): Hyprland did not answer within 5 s" check \
  "away (the unit's stop), Hyprland not answering: logged, exit 0" "" away "${hub[@]}"
setup 05e3:0610
touch "$fake/hang"
want_out="desk_kvm.back(): Hyprland did not answer within 5 s" check \
  "back, Hyprland not answering: logged, nothing more" "sleep 12" back "${hub[@]}"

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
