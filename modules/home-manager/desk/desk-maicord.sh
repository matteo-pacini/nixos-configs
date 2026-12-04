# desk-maicord mute|deafen|status: maicord's own mute and deafen through the
# Mute and Deafen entries of its tray menu (com.canonical.dbusmenu at
# /MenuBar), which run the same toggles as its buttons and need no focus or
# mapped window (README.md, "maicord").
#   mute, deafen  click that entry
#   status        print each entry's id, label and toggle-state (1 checked),
#                 tab-separated; click nothing
# maicord not running (or no session bus): exit 0, no output. No such entry:
# exit 1. Any other argument: exit 2. Entries are found by label on every
# call, because their ids follow the menu's layout.

case "${1:-}" in
mute) label=Mute ;;
deafen) label=Deafen ;;
status) label= ;;
*)
  echo "usage: desk-maicord mute|deafen|status" >&2
  exit 2
  ;;
esac

# The tray item's bus name is org.kde.StatusNotifierItem-<pid>-1, owned by the
# MaiCord process. Other tray apps use the same pattern, so the owner's exe is
# checked before anything is asked of the name, and the item's Id confirms it.
service=
while IFS=$'\t' read -r name pid; do
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
  [[ ${exe##*/} == MaiCord ]] || continue
  id=$(busctl --user --timeout=2 --json=short get-property "$name" /StatusNotifierItem \
    org.kde.StatusNotifierItem Id 2>/dev/null | jq -r '.data') || continue
  [[ $id == maicord ]] || continue
  service=$name
  break
done < <(busctl --user --json=short list --acquired 2>/dev/null |
  jq -r '.[] | select(.name | test("^org\\.kde\\.StatusNotifierItem-[0-9]+-[0-9]+$")) | [.name, (.pid | tostring)] | @tsv')

[[ -n $service ]] || exit 0

# GetLayout(parentId i, recursionDepth i, propertyNames as) -> (revision u, layout (ia{sv}av)).
items=$(busctl --user --timeout=2 --json=short call "$service" /MenuBar com.canonical.dbusmenu \
  GetLayout iias 0 1 0 |
  jq -r '.data[1][2][].data | select(.[1].label.data == "Mute" or .[1].label.data == "Deafen")
    | [.[0], .[1].label.data, (.[1]["toggle-state"].data // "")] | @tsv')

if [[ -z $label ]]; then
  if [[ -z $items ]]; then
    echo "desk-maicord: no Mute or Deafen entry in maicord's tray menu" >&2
    exit 1
  fi
  printf '%s\n' "$items"
  exit 0
fi

item=
while IFS=$'\t' read -r i l _; do
  if [[ $l == "$label" ]]; then
    item=$i
    break
  fi
done <<<"$items"
if [[ -z $item ]]; then
  echo "desk-maicord: no \"$label\" entry in maicord's tray menu" >&2
  exit 1
fi

# Event(id i, eventId s, data v, timestamp u). maicord ignores it while it
# blocks logging out, and replies all the same.
busctl --user --timeout=2 call "$service" /MenuBar com.canonical.dbusmenu Event isvu "$item" clicked i 0 0
