#!/usr/bin/env bash
# run.sh <desk-noise-filter-conf> <fixtures>: the generator's exit codes for
# every fixture state, and the conf it writes for the valid ones, parsed by
# PipeWire's spa-json-dump. Needs jq and spa-json-dump on PATH.
set -uo pipefail
gen=$1
fx=$2
work=$(mktemp -d)
fails=0

fail() {
  echo "FAIL: $*"
  fails=$((fails + 1))
}

expect_exit() { # expect_exit <code> <what> <command...>
  local want=$1 what=$2
  shift 2
  "$@" >/dev/null 2>&1
  local got=$?
  [[ $got -eq $want ]] || fail "$what: exit $got, want $want"
}

# check: 0 only for a state naming a target and its positions.
expect_exit 0 "check blue" "$gen" check "$fx/blue.json"
expect_exit 0 "check j316" "$gen" check "$fx/j316.json"
expect_exit 1 "check missing file" "$gen" check "$fx/absent.json"
for f in truncated null-target empty-target no-position empty-position bad-position not-object empty; do
  expect_exit 1 "check $f" "$gen" check "$fx/$f.json"
  expect_exit 1 "write $f" "$gen" write "$fx/$f.json" "$work/$f.conf"
  [[ ! -e $work/$f.conf ]] || fail "write $f left a conf"
done
expect_exit 1 "write missing file" "$gen" write "$fx/absent.json" "$work/absent.conf"
expect_exit 2 "check without a state" "$gen" check

# The filter-chain module's args in the conf written for <fixture>.
args() { # args <fixture>
  local conf=$work/$1.conf
  "$gen" write "$fx/$1.json" "$conf" || {
    fail "write $1"
    return 1
  }
  spa-json-dump "$conf" >"$work/$1.dump" || {
    fail "spa-json-dump $1"
    return 1
  }
  jq -c '."context.modules"[] | select(.name == "libpipewire-module-filter-chain") | .args' "$work/$1.dump" >"$work/$1.args"
}

is() { # is <fixture> <what> <jq expression on the args, true when right>
  jq -e "$3" "$work/$1.args" >/dev/null || fail "$1: $2 ($(jq -c "$3" "$work/$1.args" 2>&1))"
}

blue=alsa_input.usb-Generic_Blue_Microphones_LT_2516SG3008E862900046_111000-00.analog-stereo
if args blue; then
  is blue "audio.rate" '."audio.rate" == 48000'
  is blue "one mono DFN node" '[."filter.graph".nodes[] | select(.type == "ladspa")]
    | length == 1 and .[0].label == "deep_filter_mono"
      and (.[0].plugin | startswith("/") and endswith("/lib/ladspa/libdeep_filter_ladspa.so"))
      and .[0].control == {"Attenuation Limit (dB)": 100}'
  is blue "a copy per channel" '[."filter.graph".nodes[] | select(.type == "builtin") | [.name, .label]]
    == [["copy0", "copy"], ["copy1", "copy"]]'
  is blue "links" '."filter.graph".links
    == [{"output": "dfn:Audio Out", "input": "copy0:In"}, {"output": "dfn:Audio Out", "input": "copy1:In"}]'
  is blue "inputs and outputs" '."filter.graph".inputs == ["dfn:Audio In"]
    and ."filter.graph".outputs == ["copy0:Out", "copy1:Out"]'
  is blue "capture" '."capture.props" == {"node.name": "effect_input.noise-filter", "node.passive": true,
    "node.dont-fallback": true, "node.linger": true, "audio.position": ["MONO"]}'
  is blue "playback" "(.\"playback.props\" | .\"node.name\" == \"effect_output.noise-filter\"
    and .\"media.class\" == \"Audio/Source\" and .\"filter.smart\" == true
    and .\"filter.smart.name\" == \"noise-filter\"
    and .\"filter.smart.target\" == {\"node.name\": \"$blue\"}
    and .\"desk.noise-filter.target\" == \"$blue\"
    and .\"audio.position\" == [\"FL\", \"FR\"])"
  grep -Eq '"audio.rate": *48000' "$work/blue.conf" || fail "blue: no audio.rate in the conf text"
  [[ $(grep -o "\"$blue\"" "$work/blue.conf" | wc -l) -eq 2 ]] || fail "blue: target not named twice in the conf text"
fi

if args j316; then
  is j316 "audio.rate" '."audio.rate" == 48000'
  is j316 "no copies" '[."filter.graph".nodes[] | .name] == ["dfn"] and (."filter.graph" | has("links") | not)'
  is j316 "output" '."filter.graph".outputs == ["dfn:Audio Out"]'
  is j316 "playback" '."playback.props" | ."filter.smart.target" == {"node.name": "effect_output.j316-mic"}
    and ."desk.noise-filter.target" == "effect_output.j316-mic" and ."audio.position" == ["MONO"]'
fi

# A move rewrites the conf in place.
cp "$work/blue.conf" "$work/move.conf"
"$gen" write "$fx/j316.json" "$work/move.conf" && cmp -s "$work/move.conf" "$work/j316.conf" ||
  fail "write over an existing conf"

rm -rf "$work"
if [[ $fails -gt 0 ]]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "noise-filter-conf: all passed"
