#!/usr/bin/env bash
# Tests for desk-noise-filter (desk-noise-filter.sh) built against a fake
# pw-dump and pw-cli (pw-dump.sh, pw-cli.sh), which read and write the graph
# in $FAKE/graph.json and log their calls to $FAKE/log. The graph holds the
# filter's capture node with invented neighbours; the state file is under a
# private XDG_STATE_HOME.
# Usage: run.sh <desk-noise-filter>   (needs bash, coreutils, jq)
set -euo pipefail

helper=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export FAKE=$work/fake XDG_STATE_HOME=$work/state HOME=$work/home
mkdir -p "$FAKE" "$HOME"
state=$XDG_STATE_HOME/desk/mic.json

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

# The filter's capture node with sw:Add at $1 ("none": no Props params),
# beside a microphone and a playback stream.
graph() {
  local params='[]'
  [[ $1 != none ]] && params="[\"sw:Add\", $1, \"rnnoise:VAD Threshold (%)\", 50]"
  jq -n --argjson params "$params" '[
    {id: 31, type: "PipeWire:Interface:Node", info: {props: {"node.name": "alsa_input.usb-Test_Mic-00.mono-fallback", "media.class": "Audio/Source"}, params: {}}},
    {id: 40, type: "PipeWire:Interface:Node", info: {props: {"node.name": "effect_input.rnnoise", "media.class": "Stream/Input/Audio", "node.link-group": "filter-chain-1-2"},
      params: {Props: [{volume: 1.0}, {params: $params}]}}},
    {id: 41, type: "PipeWire:Interface:Node", info: {props: {"node.name": "effect_output.rnnoise", "media.class": "Audio/Source", "node.link-group": "filter-chain-1-2"}, params: {}}},
    {id: 50, type: "PipeWire:Interface:Node", info: {props: {"node.name": "test-player", "media.class": "Stream/Output/Audio"}, params: {}}}
  ]' >"$FAKE/graph.json"
}
run() { # args; output in $out, status in $rc, calls in $calls
  : >"$FAKE/log"
  rc=0
  out=$("$helper" "$@" 2>&1) || rc=$?
  calls=$(grep -v '^pw-dump' "$FAKE/log" || true)
}
add() { jq -c '.[] | select(.info.props."node.name" == "effect_input.rnnoise") | .info.params.Props[1].params[1]' "$FAKE/graph.json"; }

graph 1.0
run status
check "status, nothing saved: on, saved on, nothing set" '0 {"present":true,"on":true,"saved":true}' "$rc $out"
check "status writes no state file" "no file" "$([[ -e $state ]] && echo file || echo "no file")"
check "status sets nothing" "" "$calls"

run off
check "off: reports off" '0 {"present":true,"on":false,"saved":false}' "$rc $out"
check "off: sets sw:Add 0.0 on the capture node" 'pw-cli set-param effect_input.rnnoise Props { params = [ "sw:Add" 0.0 ] }' "$calls"
check "off: the filter holds 0.0" "0.0" "$(add)"
check "off: saved" '{"noiseFilter":false}' "$(jq -c . "$state")"
check "the state directory holds only mic.json" "mic.json" "$(ls -A "$XDG_STATE_HOME/desk")"

inode=$(stat -c %i "$state")
run off
check "off again: the file is not rewritten" "$inode" "$(stat -c %i "$state")"

graph 1.0 # PipeWire restarted: the filter is back to the config's value
run status
check "after a restart, status tells the truth" '{"present":true,"on":true,"saved":false}' "$out"
run apply
check "apply puts the saved off back" '0 {"present":true,"on":false,"saved":false}' "$rc $out"
check "apply: sets 0.0" 'pw-cli set-param effect_input.rnnoise Props { params = [ "sw:Add" 0.0 ] }' "$calls"

run on
check "on: reports on" '{"present":true,"on":true,"saved":true}' "$out"
check "on: sets 1.0" 'pw-cli set-param effect_input.rnnoise Props { params = [ "sw:Add" 1.0 ] }' "$calls"
check "on: saved" '{"noiseFilter":true}' "$(jq -c . "$state")"

rm -f "$FAKE/graph.json" # no filter: the host has none, or PipeWire is down
run off
check "no filter: off is saved, nothing set" '0 {"present":false,"on":null,"saved":false} ' "$rc $out $calls"
check "no filter: saved anyway" '{"noiseFilter":false}' "$(jq -c . "$state")"
run apply
check "no filter: apply sets nothing" '{"present":false,"on":null,"saved":false} ' "$out $calls"

graph none
run status
check "a filter with no readable value: on is null" '{"present":true,"on":null,"saved":false}' "$out"

graph 0.0
touch "$FAKE/ignore"
run on
check "a filter that does not take the value: on stays what it reports" '{"present":true,"on":false,"saved":true}' "$out"
rm -f "$FAKE/ignore"

echo 'not json' >"$state"
graph 0.0
run apply
check "an unreadable state file counts as on" '{"present":true,"on":true,"saved":true}' "$out"
echo '{"noiseFilter": "no"}' >"$state"
run status
check "a value that is not a boolean counts as on" '{"present":true,"on":true,"saved":true}' "$out"

run toggle
check "an unknown command: exit 2, usage on stderr" "2 usage: desk-noise-filter on|off|apply|status" "$rc $out"

exit "$failed"
