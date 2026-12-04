#!/usr/bin/env bash
# Fake systemctl for the desk-noise-filter check: logs the call and plays
# desk-noise-filter.service. restart takes the filter's source out of
# $FAKE/graph.json and puts it back on the state file's target, as the unit
# does, when that file names one; stop takes it out. $FAKE/no-unit: the unit
# does not exist; $FAKE/fail: restart and stop fail and change nothing;
# $FAKE/fail-reset: reset-failed fails. ActiveState is $FAKE/active-state's
# content, or active while the filter's source is in the graph, else inactive.
echo "systemctl $*" >>"$FAKE/log"
[[ $1 == --user ]] || exit 1
shift
unit_missing() { [[ -e $FAKE/no-unit ]]; }
case $1 in
show)
  if [[ $3 == ActiveState ]]; then
    if [[ -e $FAKE/active-state ]]; then
      cat "$FAKE/active-state"
    elif jq -e 'any(.[]; .info.props."node.name" == "effect_output.noise-filter")' "$FAKE/graph.json" >/dev/null 2>&1; then
      echo active
    else
      echo inactive
    fi
  else
    unit_missing && echo not-found || echo loaded
  fi
  ;;
reset-failed)
  ! unit_missing && [[ ! -e $FAKE/fail-reset ]]
  ;;
restart | stop)
  if unit_missing || [[ -e $FAKE/fail ]]; then
    echo "Job for $2 failed." >&2
    exit 1
  fi
  jq '[.[] | select(.info.props."node.name" != "effect_output.noise-filter")]' "$FAKE/graph.json" >"$FAKE/graph.new"
  mv "$FAKE/graph.new" "$FAKE/graph.json"
  state=$XDG_RUNTIME_DIR/desk/noise-filter.json
  if [[ $1 == restart ]] && target=$(jq -er '.target | strings' "$state" 2>/dev/null); then
    jq --arg t "$target" --argjson p "$(jq -c .position "$state")" '. + [{id: 90, type: "PipeWire:Interface:Node",
      info: {props: {"node.name": "effect_output.noise-filter", "media.class": "Audio/Source", "filter.smart": true,
        "desk.noise-filter.target": $t, "audio.position": ($p | join(","))}}}]' "$FAKE/graph.json" >"$FAKE/graph.new"
    mv "$FAKE/graph.new" "$FAKE/graph.json"
  fi
  ;;
*) exit 1 ;;
esac
