# desk-noise-filter toggle|on <node.name> | off | status: the noise filter
# on at most one microphone (desk-noise-filter.service, from
# custom.desk.audio.noiseFilter in modules/nixos/desk-audio/noise-filter.nix;
# README.md, "The noise filter").
#   on <node.name>      save that microphone, with its channel positions, as
#                       the filter's target and restart the unit, which
#                       reads the state at every start
#   off                 remove the state and stop the unit
#   toggle <node.name>  off if the running filter is on that microphone,
#                       otherwise on <node.name> (the audio panel's N); while
#                       the unit is starting and its source is not in the
#                       graph yet, the state's microphone counts as running
#   status              change nothing
# Every command prints one JSON line:
#   {"installed": <the unit exists>, "present": <the filter's source is in
#    the graph>, "target": <the running filter's microphone, or null>,
#    "saved": <the state's microphone, or null>}
# A name that is not a microphone (an Audio/Source other than a smart filter)
# exits 2 with the state untouched, as does any other argument. A failed
# systemctl call exits 1 after the line; the state is written first.
# The state is {"target": <node.name>, "position": [<channel>, …]} in
# $XDG_RUNTIME_DIR/desk/noise-filter.json, written atomically and only on
# change; no file is off. It lasts until the runtime directory goes.

unit=desk-noise-filter.service
output=effect_output.noise-filter
state_dir=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/desk
state=$state_dir/noise-filter.json

usage() {
  echo "usage: desk-noise-filter toggle|on <node.name> | off | status" >&2
  exit 2
}

case "${1:-}" in
on | toggle) [[ $# -eq 2 && -n $2 ]] || usage ;;
off | status) [[ $# -eq 1 ]] || usage ;;
*) usage ;;
esac

dump=$(timeout 5 pw-dump 2>/dev/null) || dump='[]'

node() { # node.name: its object in the graph, or null
  jq -c --arg n "$1" '[.[] | select(.type == "PipeWire:Interface:Node" and .info.props."node.name" == $n)] | first' <<<"$dump" 2>/dev/null || echo null
}

running() { # the running filter's target, or null
  node "$output" | jq -c '.info.props."desk.noise-filter.target" // null'
}

saved() { # the state's target, or null: no file, or not one object with a target and positions
  [[ -f $state ]] || {
    echo null
    return
  }
  jq -cs 'if length == 1 and (.[0] | type) == "object"
            and (.[0].target | type == "string" and length > 0)
            and (.[0].position | type == "array" and length > 0 and all(type == "string" and length > 0))
          then .[0].target else null end' "$state" 2>/dev/null || echo null
}

rc=0
systemctl_user() {
  timeout 10 systemctl --user "$@" || rc=1
}

on() {
  local mic position
  mic=$(node "$1")
  if ! jq -e --arg o "$output" '.info.props as $p
      | $p."media.class" == "Audio/Source" and $p."node.name" != $o and ($p."filter.smart" | tostring) != "true"' <<<"$mic" >/dev/null 2>&1; then
    echo "desk-noise-filter: $1 is not a microphone in the graph" >&2
    exit 2
  fi
  # audio.position is SPA JSON ("[ FL, FR ]") or a JSON array string; a node
  # without it is taken as mono.
  position=$(jq -c '.info.props."audio.position" // ""
    | [gsub("[\\[\\]\",]"; " ") | splits("\\s+") | select(. != "")]
    | if length == 0 then ["MONO"] else . end' <<<"$mic")
  local want
  want=$(jq -cn --arg t "$1" --argjson p "$position" '{target: $t, position: $p}')
  if ! jq -e --argjson w "$want" '. == $w' "$state" >/dev/null 2>&1; then
    mkdir -p "$state_dir"
    local tmp
    tmp=$(mktemp "$state_dir/.noise-filter.json.XXXXXX")
    echo "$want" >"$tmp"
    mv -f "$tmp" "$state"
  fi
  # A filter that failed too often is refused a start until this.
  timeout 10 systemctl --user reset-failed "$unit" 2>/dev/null || true
  systemctl_user restart "$unit"
}

off() {
  rm -f "$state"
  systemctl_user stop "$unit"
}

# The microphone toggle treats as filtered: the filter source's, or while
# the unit is (re)starting and that source is not there yet, the state's, so
# a second N during a restart turns it off; a failed or stopped unit has none.
toggled() {
  if [[ $(node "$output") != null ]]; then
    running
    return
  fi
  case $(timeout 10 systemctl --user show -p ActiveState --value "$unit" 2>/dev/null) in
  active | activating) saved ;;
  *) echo null ;;
  esac
}

case $1 in
on) on "$2" ;;
off) off ;;
toggle)
  if [[ $(toggled) == "$(jq -cn --arg n "$2" '$n')" ]]; then
    off
  else
    on "$2"
  fi
  ;;
esac

[[ $1 == status ]] || dump=$(timeout 5 pw-dump 2>/dev/null) || dump='[]'
installed=false
[[ $(timeout 10 systemctl --user show -p LoadState --value "$unit" 2>/dev/null) == loaded ]] && installed=true
present=false
[[ $(node "$output") != null ]] && present=true
jq -cn --argjson i "$installed" --argjson p "$present" --argjson t "$(running)" --argjson s "$(saved)" \
  '{installed: $i, present: $p, target: $t, saved: $s}'
exit "$rc"
