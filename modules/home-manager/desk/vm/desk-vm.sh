# desk-vm: runs a desk host's desk in a headless VM (lib/desk-vm.nix).
# README.md beside vm/, "desk-vm".
#
# lib/desk-vm.nix sets, before this text:
#   fakes              the fakes' package (bin/desk-vm-fixtures lists them)
#   driver[vm]         each VM's test driver, as a .drv path (not built)
#   driverInteractive[vm]  the same with a QEMU that can open a window
#   panels[vm]         the fixture panels each VM's host runs

usage() {
  cat >&2 <<'EOF'
usage: desk-vm <vm> [options] [<panel>=<fixture>...]
       desk-vm send [--id <id>] <command...>
       desk-vm --list [<vm>]

VMs: brightfalls, nightsprings-nixos (--layout laptop|docked).

Runs the VM headless (no window, no display variables, nice 19) until the
`quit` command or Ctrl+C. Fixtures given as <panel>=<fixture> are chosen
before boot; `desk-vm --list` lists them. While it runs, send commands with
`desk-vm send` (or write lines to <run>/cmd):
  shoot [name]            one PNG per head: <out>/<name>-<head>.png
  ipc <args...>           qs ipc <args...> in the guest (ipc show, ipc call ...)
  fixture <panel> <name>  switch a panel's fixture
  sync [checkout]         copy the checkout's shell into the guest, restart it
  quit                    end the VM

options:
  --layout laptop|docked  NightSprings-NixOS: the internal panel alone
                          (default), or with both external monitors
  --shot <dir>            boot, shoot every head into <dir>, end
  --out <dir>             where `shoot` writes (default ~/.cache/desk-vm)
  --id <id>               the run's name (default: the VM's); its state is
                          /run/user/$UID/desk-vm.<id>, removed at the end
  --checkout <dir>        the checkout `sync` copies from (default: the one
                          the current directory is in)
  --remote-build          build on the remote builders
                          (--max-jobs 0 --builders @/etc/nix/machines)
  --dry-run               build, print what would run, run nothing
  --interactive           ONLY when the user asks for it themselves: opens a
                          QEMU window on the user's desktop that takes
                          keyboard and mouse. Agents never pass it on their
                          own initiative.
EOF
  exit 2
}

die() {
  echo "desk-vm: $*" >&2
  exit 1
}

rt=/run/user/$(id -u)

# The live runs' directories: those whose driver is still running.
live_runs() {
  local d
  for d in "$rt"/desk-vm.*; do
    [ -f "$d/pid" ] && kill -0 "$(cat "$d/pid")" 2>/dev/null && echo "$d"
  done
  return 0
}

list() { # [vm]
  local vm
  for vm in "${!panels[@]}"; do
    [ $# -eq 0 ] || [ "$vm" = "$1" ] || [[ $vm == "$1"-* ]] || continue
    echo "$vm (* the default):"
    # shellcheck disable=SC2086 # a list of panel names
    "$fakes/bin/desk-vm-fixtures" list ${panels[$vm]}
    echo
  done
}

send() {
  local id="" run k status
  if [ "${1:-}" = --id ]; then
    [ $# -ge 2 ] || usage
    id=$2
    shift 2
  fi
  [ $# -ge 1 ] || usage
  if [ -n "$id" ]; then
    run=$rt/desk-vm.$id
  else
    mapfile -t runs < <(live_runs)
    [ ${#runs[@]} -eq 1 ] || die "${#runs[@]} desk-vm runs are live; name one with --id"
    run=${runs[0]}
  fi
  [ -p "$run/cmd" ] || die "no desk-vm run at $run"
  until [ -f "$run/ready" ]; do
    kill -0 "$(cat "$run/pid")" 2>/dev/null || die "the run at $run ended before it was ready"
    sleep 1
  done
  k=$(grep -c '^END ' "$run/reply" || true)
  printf '%q ' "$@" >"$run/cmd"
  echo >"$run/cmd"
  until [ "$(grep -c '^END ' "$run/reply" || true)" -gt "$k" ]; do
    kill -0 "$(cat "$run/pid" 2>/dev/null)" 2>/dev/null || die "the run ended without an answer"
    sleep 0.2
  done
  status=$(awk -v k="$k" '/^END / && ++n == k + 1 { print $3; exit }' "$run/reply")
  awk -v k="$k" '/^END / { if (++n > k) exit; next } n == k' "$run/reply"
  [ "$status" = ok ]
}

case ${1:-} in
"" | -h | --help) usage ;;
send)
  shift
  send "$@"
  exit
  ;;
--list)
  shift
  list "$@"
  exit
  ;;
esac

host=${1,,}
shift
layout=laptop
mode=serve
out=${XDG_CACHE_HOME:-$HOME/.cache}/desk-vm
id=""
checkout=""
remote=false
dry=false
interactive=false
fixtures=()
while [ $# -gt 0 ]; do
  case $1 in
  --layout | --shot | --out | --id | --checkout)
    [ $# -ge 2 ] || usage
    case $1 in
    --layout) layout=$2 ;;
    --shot)
      mode=shot
      out=$2
      ;;
    --out) out=$2 ;;
    --id) id=$2 ;;
    --checkout) checkout=$2 ;;
    esac
    shift 2
    ;;
  --remote-build) remote=true && shift ;;
  --dry-run) dry=true && shift ;;
  --interactive) interactive=true && shift ;;
  *=*) fixtures+=("$1") && shift ;;
  *) usage ;;
  esac
done

case $host in
brightfalls) vm=brightfalls ;;
nightsprings-nixos)
  case $layout in
  laptop | docked) vm=nightsprings-nixos-$layout ;;
  *) die "--layout is laptop or docked" ;;
  esac
  ;;
*) die "no VM $host: brightfalls or nightsprings-nixos" ;;
esac
id=${id:-$vm}
[[ $id =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "an id is lower-case letters, digits and -"
run=$rt/desk-vm.$id
out=$(realpath -m "$out")
if [ -z "$checkout" ]; then
  checkout=$(git rev-parse --show-toplevel 2>/dev/null || true)
fi

# One VM at a time (desk AGENTS.md).
mapfile -t runs < <(live_runs)
$dry || [ ${#runs[@]} -eq 0 ] ||
  die "a desk-vm run is live (${runs[*]}); one at a time: end it with desk-vm send quit"

drv=${driver[$vm]}
args=()
if $interactive; then
  drv=${driverInteractive[$vm]}
  # That driver opens a Python prompt unless told not to; desk-vm still
  # runs the script, with the FIFO.
  args=(--no-interactive)
fi
build=(nix build --no-link --print-out-paths "$drv^out")
$remote && build+=(--max-jobs 0 --builders @/etc/nix/machines)
echo "desk-vm: building $vm: ${build[*]}" >&2
built=$("${build[@]}") ||
  die "building $vm failed (if its .drv is gone, run: nix build .#legacyPackages.x86_64-linux.desk-vm.$vm.driver)"

# Headless: with no display variable the test driver starts QEMU with
# -nographic.
env_cmd=(env -u DISPLAY -u WAYLAND_DISPLAY QEMU_OPTS="-display none")
if $interactive; then
  # The driver keys its state on XDG_RUNTIME_DIR, which is moved to the run
  # directory below, so a relative Wayland display name is made absolute.
  env_cmd=(env)
  [ -z "${WAYLAND_DISPLAY:-}" ] || [[ $WAYLAND_DISPLAY == /* ]] ||
    env_cmd+=(WAYLAND_DISPLAY="${XDG_RUNTIME_DIR:-$rt}/$WAYLAND_DISPLAY")
fi
env_cmd+=(
  XDG_RUNTIME_DIR="$run"
  DESK_VM_RUN="$run"
  DESK_VM_SHARE="$run/share"
  DESK_VM_MODE="$mode"
  DESK_VM_OUT="$out"
  DESK_VM_CHOICES="${fixtures[*]}"
  DESK_VM_CHECKOUT="$checkout"
)
cmd=("${env_cmd[@]}" nice -n 19 setsid "$built/bin/nixos-test-driver" -o "$run" "${args[@]}")

if $dry; then
  printf '%q ' "${cmd[@]}"
  echo
  exit 0
fi


# A dead run's directory, if any.
rm -rf "$run"
pid=""
# shellcheck disable=SC2329 # run by the EXIT trap
cleanup() {
  if [ -n "$pid" ]; then
    # The driver leads its own process group: QEMU and virtiofsd are in it.
    kill -TERM -- "-$pid" 2>/dev/null || true
    for _ in $(seq 50); do
      pgrep -g "$pid" >/dev/null || break
      sleep 0.2
    done
    kill -KILL -- "-$pid" 2>/dev/null || true
  fi
  rm -rf "$run"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

mkdir -m 700 "$run"
mkdir -m 755 "$run/share" "$run/share/control"
mkfifo -m 600 "$run/cmd"
: >"$run/reply"
mkdir -p "$out"

"${cmd[@]}" &
pid=$!
echo "$pid" >"$run/pid"
echo "desk-vm: $vm running as $id, state in $run" >&2
status=0
wait "$pid" || status=$?
exit "$status"
