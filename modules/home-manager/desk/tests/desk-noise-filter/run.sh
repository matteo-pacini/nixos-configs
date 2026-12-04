#!/usr/bin/env bash
# Tests for desk-noise-filter (desk-noise-filter.sh) built against a fake
# pw-dump and systemctl (pw-dump.sh, systemctl.sh), which read the graph in
# $FAKE/graph.json, play the unit on it and log their calls to $FAKE/log.
# The graph holds invented microphones; the state file is under a private
# XDG_RUNTIME_DIR.
# Usage: run.sh <desk-noise-filter>   (needs bash, coreutils, jq)
set -euo pipefail

helper=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export FAKE=$work/fake XDG_RUNTIME_DIR=$work/run HOME=$work/home
mkdir -p "$FAKE" "$HOME" "$XDG_RUNTIME_DIR"
state=$XDG_RUNTIME_DIR/desk/noise-filter.json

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

A=alsa_input.usb-Test_Desk_Mic-00.analog-stereo
B=alsa_input.usb-Test_Webcam-02.analog-stereo
C=alsa_input.usb-Test_Headset-00.mono-fallback
D=alsa_input.usb-Test_Plain-00.analog-mono
# Three microphones (positions as SPA JSON, as a JSON array string, mono),
# one with no audio.position, another smart filter's source, a sink and a
# playback stream.
graph() {
  jq -n --arg a "$A" --arg b "$B" --arg c "$C" --arg d "$D" '[
    {id: 31, type: "PipeWire:Interface:Node", info: {props: {"node.name": $a, "media.class": "Audio/Source", "audio.position": "[ FL, FR ]"}}},
    {id: 32, type: "PipeWire:Interface:Node", info: {props: {"node.name": $b, "media.class": "Audio/Source", "audio.position": "[\n  \"FL\",\n  \"FR\"\n]"}}},
    {id: 33, type: "PipeWire:Interface:Node", info: {props: {"node.name": $c, "media.class": "Audio/Source", "audio.position": "[ MONO ]"}}},
    {id: 34, type: "PipeWire:Interface:Node", info: {props: {"node.name": $d, "media.class": "Audio/Source"}}},
    {id: 35, type: "PipeWire:Interface:Node", info: {props: {"node.name": "effect_output.other-filter", "media.class": "Audio/Source", "filter.smart": "true"}}},
    {id: 40, type: "PipeWire:Interface:Node", info: {props: {"node.name": "alsa_output.usb-Test_DAC-00.analog-stereo", "media.class": "Audio/Sink"}}},
    {id: 50, type: "PipeWire:Interface:Node", info: {props: {"node.name": "test-player", "media.class": "Stream/Output/Audio"}}},
    {id: 60, type: "PipeWire:Interface:Link", info: {}}
  ]' >"$FAKE/graph.json"
}
run() { # args; output in $out, status in $rc, unit calls in $calls
  : >"$FAKE/log"
  rc=0
  out=$("$helper" "$@" 2>&1) || rc=$?
  calls=$(grep -E '^systemctl --user (restart|stop|reset-failed)' "$FAKE/log" | paste -sd ';' || true)
}
line() { # installed present target saved
  jq -cn --argjson i "$1" --argjson p "$2" --argjson t "$3" --argjson s "$4" '{installed: $i, present: $p, target: $t, saved: $s}'
}
q() { jq -cn --arg v "$1" '$v'; }
saved_state() { [[ -e $state ]] && jq -c . "$state" || echo "no file"; }

graph
run status
check "status, off: nothing runs, nothing saved" "0 $(line true false null null)" "$rc $out"
check "status writes no state file" "no file" "$(saved_state)"
check "status starts and stops nothing" "" "$calls"

touch "$FAKE/no-unit"
run status
check "status without the unit: not installed" "$(line false false null null)" "$out"
rm "$FAKE/no-unit"

run on "$A"
check "on A: restarts the unit, which runs on A" "0 $(line true true "$(q "$A")" "$(q "$A")")" "$rc $out"
check "on A: clears a failed state, then restarts" "systemctl --user reset-failed desk-noise-filter.service;systemctl --user restart desk-noise-filter.service" "$calls"
check "on A: saves A's positions" "{\"target\":\"$A\",\"position\":[\"FL\",\"FR\"]}" "$(saved_state)"
check "the state is under XDG_RUNTIME_DIR/desk, alone" "noise-filter.json" "$(ls -A "$XDG_RUNTIME_DIR/desk")"

inode=$(stat -c %i "$state")
run on "$A"
check "on A again: the file is not rewritten" "$inode" "$(stat -c %i "$state")"

run toggle "$B"
check "toggle B while on A: moved, one restart, no stop" "0 $(line true true "$(q "$B")" "$(q "$B")") systemctl --user reset-failed desk-noise-filter.service;systemctl --user restart desk-noise-filter.service" "$rc $out $calls"
check "toggle B: positions from a JSON array string" "{\"target\":\"$B\",\"position\":[\"FL\",\"FR\"]}" "$(saved_state)"

run toggle "$C"
check "toggle C (mono): MONO" "{\"target\":\"$C\",\"position\":[\"MONO\"]}" "$(saved_state)"
check "toggle C: the filter is on C" "$(line true true "$(q "$C")" "$(q "$C")")" "$out"

run toggle "$C"
check "toggle C again: off, the unit stopped" "0 $(line true false null null) systemctl --user stop desk-noise-filter.service" "$rc $out $calls"
check "off: no state file" "no file" "$(saved_state)"

run toggle "$D"
check "toggle D from off: on, no audio.position taken as MONO" "0 {\"target\":\"$D\",\"position\":[\"MONO\"]}" "$rc $(saved_state)"

run off
check "off: stops, removes the state" "0 $(line true false null null) systemctl --user stop desk-noise-filter.service no file" "$rc $out $calls $(saved_state)"
run off
check "off when off: still stops, no error" "0 systemctl --user stop desk-noise-filter.service" "$rc $calls"

"$helper" on "$A" >/dev/null
before=$(saved_state)
for name in alsa_input.usb-Test_Gone-00.analog-stereo effect_output.noise-filter effect_output.other-filter alsa_output.usb-Test_DAC-00.analog-stereo test-player; do
  run on "$name"
  check "on $name: exit 2, nothing changed" "2 desk-noise-filter: $name is not a microphone in the graph  $before" "$rc $out $calls $(saved_state)"
done
run toggle effect_output.noise-filter
check "toggle on the filter's own source: exit 2" "2" "$rc"

# The running filter's target decides toggle, not the state file.
echo "{\"target\":\"$B\",\"position\":[\"FL\",\"FR\"]}" >"$state"
run toggle "$B"
check "toggle B while running on A but B saved: on B" "{\"target\":\"$B\",\"position\":[\"FL\",\"FR\"]}  $(line true true "$(q "$B")" "$(q "$B")")" "$(saved_state)  $out"

# A filter running on a microphone that is gone.
jq --arg t alsa_input.usb-Test_Gone-00.analog-stereo 'map(if .info.props."node.name" == "effect_output.noise-filter" then .info.props."desk.noise-filter.target" = $t else . end)' "$FAKE/graph.json" >"$FAKE/g" && mv "$FAKE/g" "$FAKE/graph.json"
run status
check "status: the running target may be a missing microphone" "$(line true true '"alsa_input.usb-Test_Gone-00.analog-stereo"' "$(q "$B")")" "$out"
run toggle "$A"
check "toggle A then: moved to A" "$(q "$A")" "$(jq -c .target "$state")"

for bad in 'not json' '[1]' '"x"' '{"target": 5, "position": ["MONO"]}' '{"target": "", "position": ["MONO"]}' '{"target": "x", "position": [""]}' '{"target": "x", "position": [1]}' '{"target": "x"}' '{"target": "x", "position": []}' '{"noiseFilter": true}' '{"target": "x", "position": ["MONO"]} {"target": "y", "position": ["MONO"]}'; do
  printf '%s\n' "$bad" >"$state"
  run status
  check "a malformed state reads as nothing saved: $bad" "null" "$(jq -c .saved <<<"$out")"
done
rm -f "$state"

# The unit restarting, its source not in the graph yet: the state decides.
drop_filter() { jq '[.[] | select(.info.props."node.name" != "effect_output.noise-filter")]' "$FAKE/graph.json" >"$FAKE/g" && mv "$FAKE/g" "$FAKE/graph.json"; }
"$helper" on "$B" >/dev/null
drop_filter
echo activating >"$FAKE/active-state"
run toggle "$B"
check "toggle B, source absent, unit activating, B saved: off" "0 systemctl --user stop desk-noise-filter.service no file" "$rc $calls $(saved_state)"
"$helper" on "$B" >/dev/null
drop_filter
echo active >"$FAKE/active-state"
run toggle "$A"
check "toggle A, source absent, unit active, B saved: moved to A" "systemctl --user reset-failed desk-noise-filter.service;systemctl --user restart desk-noise-filter.service $(q "$A")" "$calls $(jq -c .target "$state")"
"$helper" on "$B" >/dev/null
drop_filter
echo failed >"$FAKE/active-state"
run toggle "$B"
check "toggle B, source absent, unit failed, B saved: on B again" "0 systemctl --user reset-failed desk-noise-filter.service;systemctl --user restart desk-noise-filter.service $(q "$B")" "$rc $calls $(jq -c .target "$state")"
rm "$FAKE/active-state"

touch "$FAKE/fail-reset"
run on "$C"
check "reset-failed failing: the restart still runs, on C" "0 systemctl --user reset-failed desk-noise-filter.service;systemctl --user restart desk-noise-filter.service $(q "$C")" "$rc $calls $(jq -c .target <<<"$out")"
rm "$FAKE/fail-reset"
"$helper" on "$A" >/dev/null

touch "$FAKE/fail"
run on "$B"
check "systemctl failing: exit 1, the answer still printed, the graph unchanged" "1 $(q "$A")" "$rc $(tail -n1 <<<"$out" | jq -c .target)"
check "systemctl failing: its message on stderr" "Job for desk-noise-filter.service failed." "$(head -n1 <<<"$out")"
check "systemctl failing: the state is saved" "$(q "$B")" "$(jq -c .target "$state")"
run off
check "systemctl failing on off: exit 1, the state removed" "1 no file" "$rc $(saved_state)"
rm "$FAKE/fail"

rm "$FAKE/graph.json"
run on "$A"
check "PipeWire down: on refuses (exit 2)" "2" "$rc"
run status
check "PipeWire down: status still answers" "0 $(line true false null null)" "$rc $out"

usage="usage: desk-noise-filter toggle|on <node.name> | off | status"
for args in "" "on" "toggle" "off x" "status x" "apply" "on a b"; do
  # shellcheck disable=SC2086
  run $args
  check "usage: '$args' exits 2" "2 $usage" "$rc $out"
done

exit "$failed"
