# desk-typec-reprobe: brings back a USB-C display that DRM reports
# `disconnected` while its Type-C port controller still has DP connected
# (bit 8) and HPD high (bit 15) in its data status, register 0x5f
# (custom.desk.kvm.typecReprobe; README.md, "Held hot-plug"), however it
# went dark. With kernel 9125b31 nothing else reconnects such a port:
# - when the display firmware drops a sink that still asserts HPD (a KVM
#   holding HPD while switched away, the link timing out), drm/apple
#   relinks only within 10 s of link-up (dcp-relink.h:72-84,
#   DCP_RELINK_LINKUP_MS); any later drop is handled as an unplug;
# - tipd (i2c driver tps6598x) reports DP state only on an interrupt, when
#   data status changes, and the display route ignores a state equal to the
#   one it last applied (dcp-fabric.c:1870), so an HPD that stays high
#   never reconnects.
# Unbinding the controller puts its mux in SAFE; binding it attaches the port
# again with its current DP and HPD state, which the route takes as new.
# Runs as root: it reads tipd's debugfs and writes the driver's unbind/bind.
#
#   desk-typec-reprobe        one pass over the ports, every port's state
#                             logged (desk-typec-reprobe.service)
#   desk-typec-reprobe watch  a pass every 5 s, a port's state logged when it
#                             changes (desk-typec-watch.service)
#
# Nothing is rebound while the KVM switch is away: DP and HPD high with the
# connector disconnected is also the state of a monitor the switch has taken
# to another machine while holding HPD, and a rebind would attach this Mac to
# the switch again. The switch counts as here only while its USB hub
# (DESK_TYPEC_HUB, `VENDOR:PRODUCT PORT` as desk-kvm takes them) is at its
# port and the desk user's (DESK_TYPEC_USER) desk-kvm-away file, which
# hypr/kvm.lua's away() writes, does not exist. Either unset, or the user
# unknown: nothing is rebound.
#
# A controller is rebound only when all of these hold, else its state and the
# reason are logged and it is left alone:
# - its port maps to a DRM connector (below) and that connector is
#   `disconnected`;
# - its Type-C port has a partner;
# - its own power supply reads `online` 0: never the port the Mac is charging
#   from, and never when that cannot be read;
# - no USB device sits behind the USB controllers its connector is wired to
#   (an unbind drops the port's USB);
# - data status has DP and HPD, still so (and the connector still
#   disconnected) 3 s later: an HPD rise the driver did get an interrupt for
#   connects the connector well within that;
# - the controller has not been rebound in the last 2 minutes (state in
#   /run/desk-typec-reprobe): longer than the burst of triggers one switch
#   back brings, short enough that a quick away-and-back still recovers.
#
# The watch also rebinds a controller whose connector stays `connected`
# with no CRTC (DRM's `enabled` reads `disabled`) or with no EDID while the
# desktop wants it lit. Once, a switch back brought no hot-plug and left
# DP-1 and DP-2 with no CRTC, with HPD high on their ports; with the switch
# away and HPD held they were seen connected with no EDID, which only a
# reconnect brings back. No CRTC is also the state of an output turned off
# on purpose, or in the middle of a modeset, so all of the above must hold
# (with `connected, no CRTC` or `connected, no EDID` for `disconnected`, and
# no 3 s re-check), and also, at 4 passes in a row (15 s at least):
# - the desk user's desk-kvm-on exists: desk-kvm has finished a switch back
#   or a session start with the switch here, and no away since;
# - exactly one Hyprland runs for that user (its instance directory's
#   hyprland.lock names a live Hyprland process), it answers `hyprctl -j
#   monitors all` within 2 s, run as the user, and lists the monitor
#   enabled with DPMS on. A rebind brings a hot-plug and a connector scan,
#   and the state above was once followed by Hyprland hanging in one, so
#   never while its IPC does not answer.
# A modeset takes under a second, and desk-kvm removes desk-kvm-on before
# it turns outputs off or on, so neither lasts 4 passes. The one-pass
# service never acts on this state.
#
# The mapping from controller to connector repeats drm/apple's (dcp-fabric.c
# dcp_typec_port_get, apple_drv.c apple_probe_typec_ports): one DP connector
# per Type-C port, numbered from DP-1 in the order of the port list, which
# takes each display pipeline's typec-routes in device-tree order (reg order
# in the dts) and sorts them by connector node name. Every pipeline must give
# the same list, the card must have exactly that many DP connectors, and a
# connected connector's port must have a partner; otherwise there is no
# mapping and nothing is done.
#
# DESK_TYPEC_SYSFS, _DT, _DEBUGFS, _RUN, _RUNUSER and _PROC replace /sys,
# /proc/device-tree, /sys/kernel/debug, the state directory, /run/user and
# /proc, for the tests.
# Until drm/apple reconnects a Type-C sink dropped after the relink window
# while its port still has HPD high (no upstream issue or PR yet):
# WAIT-FOR manual: none (checked 2026-11-30)

export LC_ALL=C
sys=${DESK_TYPEC_SYSFS:-/sys}
dt=${DESK_TYPEC_DT:-/proc/device-tree}
dbg=${DESK_TYPEC_DEBUGFS:-/sys/kernel/debug}
run=${DESK_TYPEC_RUN:-/run/desk-typec-reprobe}
runuser=${DESK_TYPEC_RUNUSER:-/run/user}
proc=${DESK_TYPEC_PROC:-/proc}
hub=${DESK_TYPEC_HUB:-} user=${DESK_TYPEC_USER:-}
drv=tps6598x
interval=5 settle=3 limit=120
dark_passes=4

log() { echo "desk-typec-reprobe: $*"; }

# A device-tree property as hex bytes, and a cell as a number.
hex() { od -An -tx1 "$1" | tr -d ' \n'; }
u32() { echo $((16#$(hex "$1" | cut -c1-8))); }

# A node is used unless its status says otherwise (of_device_is_available).
available() {
  local s
  [ -e "$1/status" ] || return 0
  s=$(tr -d '\0' <"$1/status")
  [ "$s" = okay ] || [ "$s" = ok ]
}

# The device node an endpoint belongs to (of_graph_get_port_parent).
port_parent() {
  local p
  p=$(dirname "$(dirname "$1")")
  [ "$(basename "$p")" = ports ] && p=$(dirname "$p")
  echo "$p"
}

# The remote-endpoint files of a node's graph ports.
remote_endpoints() {
  local f
  for f in "$1"/port/endpoint*/remote-endpoint "$1"/ports/port*/endpoint*/remote-endpoint; do
    [ -e "$f" ] && echo "$f"
  done
  return 0
}

# Filled by map_ports: port i is controller ctl[i] and connector con[i]
# (sysfs name, `card1-DP-1`); usbdevs[controller] lists the platform devices
# its connector is wired to, or holds "unresolved".
ctl=() con=()
declare -A usbdevs
why=

map_ports() {
  ctl=() con=() usbdevs=() why=
  local root f n d routes dcp r reg i j name list ref=
  local -A endpoint=() controller=() platform=() connector_of=()
  local -a items order names ep

  root=$(realpath -e "$dt" 2>/dev/null) || {
    why="no device tree at $dt"
    return 1
  }
  while IFS= read -r -d '' f; do
    endpoint[$(hex "$f")]=$(dirname "$f")
  done < <(find "$root" -path '*endpoint*' -name phandle -print0)
  for d in "$sys/bus/i2c/drivers/$drv"/*/; do
    d=${d%/}
    [ -e "$d/of_node" ] || continue
    controller[$(realpath "$d/of_node")]=$(basename "$d")
  done
  while IFS= read -r -d '' f; do
    platform[$(realpath "$f")]=$(dirname "$f")
  done < <(find "$sys/devices/platform" -maxdepth 4 -name of_node -print0 2>/dev/null)

  while IFS= read -r routes; do
    dcp=$(dirname "$routes")
    available "$dcp" || continue
    items=()
    for r in "$routes"/*/; do
      r=${r%/}
      available "$r" || continue
      [ -e "$r/reg" ] || {
        why="$r has no reg"
        return 1
      }
      reg=$(u32 "$r/reg")
      mapfile -t ep < <(remote_endpoints "$r")
      [ "${#ep[@]}" = 1 ] || {
        why="$r has ${#ep[@]} endpoints, not 1"
        return 1
      }
      f=${endpoint[$(hex "${ep[0]}")]:-}
      [ -n "$f" ] || {
        why="$r: its remote endpoint is not in the device tree"
        return 1
      }
      f=$(port_parent "$f")
      n=${controller[$(dirname "$f")]:-}
      [ -n "$n" ] || {
        why="$r: connector $f is under no $drv controller"
        return 1
      }
      connector_of[$n]=$f
      items+=("$reg $(basename "$f") $n")
    done
    # dcp_typec_port_get: in route order, each new port goes before the
    # first one whose node name sorts after it.
    order=() names=()
    while read -r reg name n; do
      for i in "${!order[@]}"; do
        [ "${order[$i]}" = "$n" ] && continue 2
      done
      j=${#order[@]}
      for i in "${!order[@]}"; do
        if [[ $name < ${names[$i]} ]]; then
          j=$i
          break
        fi
      done
      order=("${order[@]:0:j}" "$n" "${order[@]:j}")
      names=("${names[@]:0:j}" "$name" "${names[@]:j}")
    done < <(printf '%s\n' "${items[@]}" | sort -n)
    list="${order[*]}"
    if [ -z "$ref" ]; then
      ref=$list
    elif [ "$list" != "$ref" ]; then
      why="the display pipelines list their ports differently ($ref; $list)"
      return 1
    fi
  done < <(find "$root" -mindepth 2 -maxdepth 3 -type d -name typec-routes | sort)
  [ -n "$ref" ] || {
    why="no display pipeline with Type-C routes"
    return 1
  }
  read -ra ctl <<<"$ref"

  local -a dps=()
  for d in "$sys/class/drm"/card*-DP-*; do
    [ -e "$d" ] && dps+=("$(basename "$d")")
  done
  [ "${#dps[@]}" = "${#ctl[@]}" ] || {
    why="${#ctl[@]} Type-C ports but ${#dps[@]} DP connectors"
    return 1
  }
  local card=${dps[0]%%-*}
  for i in "${!ctl[@]}"; do
    con[i]=$card-DP-$((i + 1))
    [ -e "$sys/class/drm/${con[i]}" ] || {
      why="no connector ${con[i]} (have ${dps[*]})"
      return 1
    }
    if [ "$(cat "$sys/class/drm/${con[i]}/status")" = connected ] &&
      ! partner "${ctl[i]}"; then
      why="${con[i]} is connected but ${ctl[i]}'s port has no partner"
      return 1
    fi
  done

  for n in "${ctl[@]}"; do
    list=
    while IFS= read -r f; do
      d=${endpoint[$(hex "$f")]:-}
      if [ -z "$d" ]; then
        list=unresolved
        break
      fi
      d=$(port_parent "$d")
      [ -n "${platform[$d]:-}" ] && list+=" ${platform[$d]}"
    done < <(remote_endpoints "${connector_of[$n]}")
    usbdevs[$n]=${list# }
  done
}

partner() {
  local p
  for p in "$sys/bus/i2c/devices/$1"/typec/port*/port*-partner; do
    [ -e "$p" ] && return 0
  done
  return 1
}

# Fails unless the controller's own power supply reads online 0.
power_guard() {
  local -a psy=("$sys/bus/i2c/devices/$1"/power_supply/*/online)
  local v
  if [ "${#psy[@]}" != 1 ] || ! v=$(cat "${psy[0]}" 2>/dev/null); then
    guard="power supply unreadable"
    return 1
  fi
  if [ "$v" != 0 ]; then
    guard="power supply online $v (the Mac's power source)"
    return 1
  fi
}

# Fails if a USB device is behind the controller's port, or that cannot be
# told.
usb_guard() {
  local d u
  local -a devs
  if [ "${usbdevs[$1]:-}" = unresolved ]; then
    guard="USB wiring unresolved"
    return 1
  fi
  read -ra devs <<<"${usbdevs[$1]:-}"
  for d in "${devs[@]}"; do
    for u in "$d"/usb[0-9]*/[0-9]*-[0-9]* "$d"/*/usb[0-9]*/[0-9]*-[0-9]*; do
      [ -e "$u" ] || continue
      [[ $(basename "$u") == *:* ]] && continue
      guard="USB device $(basename "$u") behind it"
      return 1
    done
  done
}

# tipd's data status (register 0x5f), little-endian: one I2C read. The regs
# file reads the register its offset selects, so a single 4-byte read there.
data_status() {
  local h
  h=$(dd if="$dbg/usb/tipd/$1/regs" bs=4 count=1 iflag=skip_bytes skip=$((0x5f)) \
    status=none 2>/dev/null | od -An -tx1 | tr -d ' \n') || return 1
  [ ${#h} = 8 ] || return 1
  echo $((16#${h:6:2}${h:4:2}${h:2:2}${h:0:2}))
}

status() { cat "$sys/class/drm/$1/status" 2>/dev/null || echo unreadable; }

# Succeeds while the KVM switch is here, and sets `uid` to the desk user's;
# else sets `away` to why not.
kvm_here() {
  local id port dev
  read -r id port <<<"$hub"
  if [ -z "${id:-}" ] || [ -z "${port:-}" ] || [ -z "$user" ]; then
    away="the KVM's hub or the desk user not given"
    return 1
  fi
  dev=$sys/bus/usb/devices/$port
  if [ "$(cat "$dev/idVendor" 2>/dev/null):$(cat "$dev/idProduct" 2>/dev/null)" != "$id" ]; then
    away="the KVM's hub $id is not at $port"
    return 1
  fi
  if ! uid=$(id -u "$user" 2>/dev/null); then
    away="no user $user"
    return 1
  fi
  if [ -e "$runuser/$uid/desk-kvm-away" ]; then
    away="$runuser/$uid/desk-kvm-away exists"
    return 1
  fi
}

held() { (($1 >> 8 & 1)) && (($1 >> 15 & 1)); }

# Fails unless desk-kvm has the monitors on (desk-kvm.sh).
desk_wants() {
  [ -e "$runuser/$uid/desk-kvm-on" ]
}

# Fails unless the desk user's one running Hyprland answers and lists monitor
# $1 enabled with DPMS on; then `hypr` says why.
hypr_wants() {
  local d pid sig='' found=0 out v
  for d in "$runuser/$uid"/hypr/*/; do
    [ -e "$d.socket.sock" ] || continue
    pid=$(head -n 1 "${d}hyprland.lock" 2>/dev/null) || continue
    [[ $pid =~ ^[0-9]+$ ]] || continue
    [[ $(cat "$proc/$pid/comm" 2>/dev/null) == *Hyprland* ]] || continue
    sig=$(basename "$d")
    found=$((found + 1))
  done
  if [ "$found" != 1 ]; then
    hypr="$found running Hyprland instances, not 1"
    return 1
  fi
  if ! out=$(timeout 2 setpriv --reuid="$uid" --regid="$gid" --clear-groups -- \
    env XDG_RUNTIME_DIR="$runuser/$uid" HYPRLAND_INSTANCE_SIGNATURE="$sig" \
    hyprctl -j monitors all 2>/dev/null); then
    hypr="Hyprland did not answer within 2 s"
    return 1
  fi
  if ! v=$(jq -r --arg n "$1" '.[] | select(.name == $n) | "\(.disabled) \(.dpmsStatus)"' \
    <<<"$out" 2>/dev/null); then
    hypr="Hyprland's monitor list unreadable"
    return 1
  fi
  case $v in
  "false true") return 0 ;;
  "") hypr="Hyprland does not list $1" ;;
  *) hypr="Hyprland has $1 off (disabled, DPMS: $v)" ;;
  esac
  return 1
}

# Whether connector $1 has an EDID: DRM's copy, no read from the monitor.
has_edid() {
  [ "$(head -c 1 "$sys/class/drm/$1/edid" 2>/dev/null | wc -c)" = 1 ]
}

# Sets `state` for port i; succeeds when its controller is to be rebound.
examine() {
  local n=${ctl[$1]} c=${con[$1]} s v
  s=$(status "$c")
  if [ "$s" = connected ] && [ "$(cat "$sys/class/drm/$c/enabled" 2>/dev/null)" = disabled ]; then
    state="$c connected, no CRTC"
    return 1
  fi
  if [ "$s" = connected ] && ! has_edid "$c"; then
    state="$c connected, no EDID"
    return 1
  fi
  if [ "$s" != disconnected ]; then
    state="$c $s"
    return 1
  fi
  if ! partner "$n"; then
    state="$c disconnected, no partner"
    return 1
  fi
  if ! power_guard "$n" || ! usb_guard "$n"; then
    state="$c disconnected, partner; skipped: $guard"
    return 1
  fi
  if ! v=$(data_status "$n"); then
    state="$c disconnected, partner; data status unreadable"
    return 1
  fi
  state=$(printf '%s disconnected, partner; data status 0x%08x DP %d HPD %d' \
    "$c" "$v" $((v >> 8 & 1)) $((v >> 15 & 1)))
  held "$v"
}

# Adds to `state` for port i, connected with no CRTC or no EDID as examine
# set it; succeeds when this pass counts towards a rebind.
examine_dark() {
  local n=${ctl[$1]} c=${con[$1]} v
  if ! desk_wants; then
    state+="; no desk-kvm-on"
    return 1
  fi
  if ! partner "$n"; then
    state+=", no partner"
    return 1
  fi
  if ! power_guard "$n" || ! usb_guard "$n"; then
    state+="; skipped: $guard"
    return 1
  fi
  if ! hypr_wants "${c#*-}"; then
    state+="; $hypr"
    return 1
  fi
  if ! v=$(data_status "$n"); then
    state+="; data status unreadable"
    return 1
  fi
  state+=$(printf '; Hyprland has it on; data status 0x%08x DP %d HPD %d' \
    "$v" $((v >> 8 & 1)) $((v >> 15 & 1)))
  held "$v"
}

# Whether connector $1 is lit again after a rebind for $2 (held or dark).
lit() {
  [ "$(status "$1")" = connected ] || return 1
  [ "$2" != dark ] || { [ "$(cat "$sys/class/drm/$1/enabled" 2>/dev/null)" = enabled ] && has_edid "$1"; }
}

# rebind <controller> <connector> <held|dark>
rebind() {
  local n=$1 c=$2 why=$3 last now t
  now=$(date +%s)
  if last=$(cat "$run/$n" 2>/dev/null) && [[ $last =~ ^[0-9]+$ ]] &&
    ((now - last < limit)); then
    log "$n: rebound $((now - last)) s ago, limit $limit s: nothing done"
    return 0
  fi
  echo "$now" >"$run/$n"
  log "$n: unbind ($c $why)"
  if ! echo "$n" >"$sys/bus/i2c/drivers/$drv/unbind"; then
    log "$n: unbind failed"
    return 0
  fi
  sleep 2
  log "$n: bind"
  if ! echo "$n" >"$sys/bus/i2c/drivers/$drv/bind"; then
    log "$n: bind failed: the port has no driver until 'echo $n > /sys/bus/i2c/drivers/$drv/bind' succeeds or a reboot"
    return 0
  fi
  for t in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    if lit "$c" "$why"; then
      log "$n: $c connected ${t} s after the bind"
      return 0
    fi
  done
  log "$n: $c still $(status "$c") ($(cat "$sys/class/drm/$c/enabled" 2>/dev/null || true)) 10 s after the bind"
}

# One pass. With $1 = quiet, a port's state is logged only when it differs
# from the last pass's.
declare -A last_state dark_seen
last_away=
uid='' gid=''
pass() {
  local i n c state guard away hypr
  # Checked before any port is read, and again before a rebind.
  if ! kvm_here; then
    if [ "${1:-}" != quiet ] || [ "$last_away" != "$away" ]; then
      log "KVM away ($away): no port examined, nothing done"
      last_away=$away
    fi
    last_state=() dark_seen=()
    return 0
  fi
  last_away=
  gid=$(id -g "$user")
  for i in "${!ctl[@]}"; do
    n=${ctl[i]} c=${con[i]}
    if examine "$i"; then
      dark_seen[$n]=0
      log "$n: $state; checking again in $settle s"
      last_state[$n]=
      sleep "$settle"
      if ! examine "$i"; then
        log "$n: $state: it changed, a hot-plug the driver saw: nothing done"
        continue
      fi
      if ! kvm_here; then
        log "$n: KVM away ($away) during the check: nothing done"
        continue
      fi
      rebind "$n" "$c" held
    elif [ "${1:-}" = quiet ] && { [ "$state" = "$c connected, no CRTC" ] ||
      [ "$state" = "$c connected, no EDID" ]; } && examine_dark "$i"; then
      dark_seen[$n]=$((${dark_seen[$n]:-0} + 1))
      last_state[$n]=
      if ((dark_seen[$n] < dark_passes)); then
        log "$n: $state; pass ${dark_seen[$n]} of $dark_passes"
      else
        log "$n: $state; $dark_passes passes in a row"
        dark_seen[$n]=0
        rebind "$n" "$c" dark
      fi
    else
      dark_seen[$n]=0
      if [ "${1:-}" != quiet ] || [ "${last_state[$n]:-}" != "$state" ]; then
        log "$n: $state: nothing done"
        last_state[$n]=$state
      fi
    fi
  done
}

mkdir -p "$run"
exec 9>"$run/lock"

case ${1:-} in
"")
  flock 9
  if ! map_ports; then
    log "no mapping from Type-C controllers to connectors: $why; nothing done"
    exit 0
  fi
  for i in "${!ctl[@]}"; do log "port $i: ${ctl[i]} -> ${con[i]}"; done
  pass
  ;;
watch)
  flock 9
  if ! map_ports; then
    log "no mapping from Type-C controllers to connectors: $why"
    exit 1
  fi
  for i in "${!ctl[@]}"; do log "port $i: ${ctl[i]} -> ${con[i]}"; done
  flock -u 9
  while :; do
    flock 9
    pass quiet
    flock -u 9
    sleep "$interval"
  done
  ;;
*)
  echo "usage: desk-typec-reprobe [watch]" >&2
  exit 2
  ;;
esac
