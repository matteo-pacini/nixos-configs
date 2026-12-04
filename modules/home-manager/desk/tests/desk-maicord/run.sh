#!/usr/bin/env bash
# desk-maicord against the fake busctl (busctl.sh) and a process whose exe is
# named MaiCord. Usage: run.sh <desk-maicord> <bash> <fixtures dir>
set -euo pipefail
helper=$1 bash=$2 fixtures=$3
work=$(mktemp -d)
export FAKE=$work/fake
mkdir -p "$FAKE"
cp "$bash" "$work/MaiCord"
# Not a lone `sleep 60`: bash would exec it, and the exe would stop being MaiCord.
"$work/MaiCord" -c 'sleep 60; true' &
maicord=$!
trap 'kill "$maicord" 2>/dev/null || true; rm -rf "$work"' EXIT
# Until the fork has exec'd, its exe is still bash: wait up to 5 s.
for _ in $(seq 50); do
  [[ $(readlink "/proc/$maicord/exe") == */MaiCord ]] && break
  sleep 0.1
done
[[ $(readlink "/proc/$maicord/exe") == */MaiCord ]] || { echo "FAIL the fake MaiCord process never exec'd"; exit 1; }
mine=org.kde.StatusNotifierItem-$maicord-1
theirs=org.kde.StatusNotifierItem-$$-1 # this script: another tray app, exe bash

failed=0
check() { # name expected actual
  if [ "$2" == "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/     /' || true
    failed=1
  fi
}
tray() { # name pid ...: the tray names busctl lists
  : >"$FAKE/calls"
  local json= sep=
  while [ $# -gt 0 ]; do
    json+="$sep{\"name\":\"$1\",\"pid\":$2}"
    sep=,
    shift 2
  done
  echo "[$json]" >"$FAKE/list.json"
}
run() { # args; sets rc, out, err
  rc=0
  out=$("$helper" "$@" 2>"$work/err") || rc=$?
  err=$(cat "$work/err")
}
events() { grep -o 'Event isvu [0-9]*' "$FAKE/calls" | tr '\n' ' ' || true; }
asked() { grep -c -- "$1" "$FAKE/calls" || true; }

tray
run bogus
check "an unknown argument exits 2" 2 "$rc"
run
check "no argument exits 2" 2 "$rc"

run mute
check "maicord not running: exit 0, no output, no question asked" "0||0" "$rc|$out|$(asked get-property)"
run status
check "status, maicord not running: exit 0, no output" "0|" "$rc|$out"

tray "$theirs" $$
echo maicord >"$FAKE/id.$theirs"
run mute
check "another app's tray name: its exe is not MaiCord, so it is never asked" "0|0" "$rc|$(asked "$theirs")"

tray "$mine" "$maicord"
echo other >"$FAKE/id.$mine"
run mute
check "a MaiCord exe whose Id is not maicord: no menu read, no click" "0|0" "$rc|$(asked GetLayout)"

tray "$theirs" $$ "$mine" "$maicord"
echo maicord >"$FAKE/id.$mine"
cp --no-preserve=mode "$fixtures/layout.json" "$FAKE/layout.json"
run mute
check "mute clicks Mute (3), and only maicord is asked" "0|Event isvu 3 |0" "$rc|$(events)|$(asked "$theirs")"
tray "$mine" "$maicord"
run deafen
check "deafen clicks Deafen (4)" "0|Event isvu 4 " "$rc|$(events)"
tray "$mine" "$maicord"
run status
check "status prints id, label, toggle-state and clicks nothing" \
  "0|$(printf '3\tMute\t1\n4\tDeafen\t0')|" "$rc|$out|$(events)"

cp --no-preserve=mode "$fixtures/layout-deafen-only.json" "$FAKE/layout.json"
tray "$mine" "$maicord"
run deafen
check "an entry's id is found by its label (Deafen at 8)" "0|Event isvu 8 " "$rc|$(events)"
tray "$mine" "$maicord"
run mute
check "no Mute entry: exit 1, says so, clicks nothing" "1|1|" "$rc|$(grep -c '"Mute"' <<<"$err")|$(events)"

exit $failed
