# desk-noise-filter on|off|apply|status: the noise filter in front of the
# default microphone (the RNNoise smart filter of custom.desk.audio.noiseFilter,
# modules/nixos/desk-audio/noise-filter.nix; README.md, "Audio panel").
#   on, off  save the choice and set it on the filter, if it is there
#   apply    set the saved choice on the filter (on when nothing is saved);
#            run each time the filter's capture node appears, because a
#            PipeWire restart puts it back to the config's value
#   status   change nothing
# Every command prints one JSON line:
#   {"present": <the filter is in the graph>, "on": <what the filter reports,
#    null when absent or unreadable>, "saved": <the saved choice>}
# Any other argument: exit 2. The choice is {"noiseFilter": true|false} in
# $XDG_STATE_HOME/desk/mic.json, written atomically and only on change.

node=effect_input.rnnoise
state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/desk
state=$state_dir/mic.json

case "${1:-}" in
on | off | apply | status) ;;
*)
  echo "usage: desk-noise-filter on|off|apply|status" >&2
  exit 2
  ;;
esac

saved() {
  local v
  v=$(jq -r 'if (.noiseFilter | type) == "boolean" then .noiseFilter else "unset" end' "$state" 2>/dev/null) || v="unset"
  [[ $v == false ]] && echo false || echo true
}

save() {
  jq -e --argjson v "$1" '.noiseFilter == $v' "$state" >/dev/null 2>&1 && return 0
  mkdir -p "$state_dir"
  local tmp
  tmp=$(mktemp "$state_dir/.mic.json.XXXXXX")
  jq -n --argjson v "$1" '{noiseFilter: $v}' >"$tmp"
  mv -f "$tmp" "$state"
}

# The filter's "sw:Add" control (1 = RNNoise, 0 = the dry path), from the
# capture node's Props: "absent" without the node, "" when it has no value.
current() {
  local dump
  dump=$(timeout 5 pw-dump "$node" 2>/dev/null) || dump='[]'
  jq -r --arg n "$node" '
    [.[] | select(.type == "PipeWire:Interface:Node" and .info.props."node.name" == $n)] | first
    | if . == null then "absent" else
        [.info.params.Props[]?.params // empty | . as $p
         | range(0; length; 2) | select($p[.] == "sw:Add") | $p[. + 1]] | first // ""
      end' <<<"$dump" 2>/dev/null || echo absent
}

set_filter() { # true|false
  local add=0.0
  [[ $1 == true ]] && add=1.0
  timeout 5 pw-cli set-param "$node" Props "{ params = [ \"sw:Add\" $add ] }" >/dev/null 2>&1 || true
}

case $1 in
on) save true ;;
off) save false ;;
esac

want=$(saved)
now=$(current)
if [[ $1 != status && $now != absent ]]; then
  set_filter "$want"
  now=$(current)
fi

case $now in
absent) present=false on=null ;;
"") present=true on=null ;;
*)
  present=true
  on=$(jq -n --argjson v "$now" '$v >= 0.5')
  ;;
esac
jq -cn --argjson p "$present" --argjson o "$on" --argjson s "$want" '{present: $p, on: $o, saved: $s}'
