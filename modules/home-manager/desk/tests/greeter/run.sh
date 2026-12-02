#!/usr/bin/env bash
# desk-greeter and desk-greeter-shell (modules/nixos/desk-greeter) against
# fake Hyprland, hyprctl, qs, systemd-cat, desk-kvm and tuigreet: the text
# greeter starts whenever the login screen ends without writing `launched`
# (never ready, as when its QML fails to load; no monitor; a crash after
# ready; Hyprland ending, as Ctrl+Alt+BackSpace ends it; no runtime
# directory), and only then; a signal from greetd ends it quietly; the KVM
# switch's hub decides the state file kvm.lua reads, and its changes call
# desk-kvm.
# Usage: run.sh <desk-greeter.sh> <desk-greeter-shell.sh>
#   (needs bash, coreutils, grep and sed on PATH)
set -euo pipefail

wrapper=$1 runner=$2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
real_path=$PATH

# Each fake logs to $FAKE/log; the qs fake's behaviour is $FAKE/mode.
fake() { # name; body on stdin
  {
    echo "#!$(command -v bash)"
    echo 'set -u'
    cat
  } >"$bin/$1"
  chmod +x "$bin/$1"
}
fake systemd-cat <<'EOF'
tag=
while [ $# -gt 0 ]; do
  case $1 in
  -t) tag=$2; shift 2 ;;
  -p) shift 2 ;;
  *) break ;;
  esac
done
if [ $# -gt 0 ]; then exec "$@"; fi
sed "s/^/journal $tag: /" >>"$FAKE/log"
EOF
# Starts the command hyprland.lua starts, then runs until hyprctl asks it to
# exit; "hyprland-fails" exits at once, "hyprland-quits" exits 1 s after
# starting the shell, as Ctrl+Alt+BackSpace would.
fake Hyprland <<'EOF'
echo "Hyprland $* XDG_DATA_HOME=$XDG_DATA_HOME kvm-away=$([ -e "$XDG_RUNTIME_DIR/desk-kvm-away" ] && echo yes || echo no)" >>"$FAKE/log"
mode=$(cat "$FAKE/mode")
[ "$mode" = hyprland-fails ] && exit 1
"$DESK_GREETER_SHELL" &
for _ in $(seq 1200); do
  [ -e "$FAKE/exit" ] && exit 0
  [ "$mode" = hyprland-quits ] && [ -e "$FAKE/quit-now" ] && exit 0
  sleep 0.05
done
echo "Hyprland: never asked to exit" >>"$FAKE/log"
exit 3
EOF
fake hyprctl <<'EOF'
echo "hyprctl $*" >>"$FAKE/log"
[ "$*" = "dispatch hl.dsp.exit()" ] && : >"$FAKE/exit"
exit 0
EOF
# qs run: by mode, writes `launched` and exits 0; never answers ready; answers
# "no monitor"; crashes 0.5 s after answering ready; or (hyprland-quits) is
# ended when the compositor goes.
fake qs <<'EOF'
mode=$(cat "$FAKE/mode")
if [ "$1" = ipc ]; then
  case $mode in
  never-ready) exit 1 ;;
  no-monitor) echo "no monitor" ;;
  *) echo ready; : >"$FAKE/ready" ;;
  esac
  exit 0
fi
echo "qs $* XDG_CONFIG_HOME=$XDG_CONFIG_HOME user=$DESK_GREETER_USER" >>"$FAKE/log"
case $mode in
launch)
  until [ -e "$FAKE/ready" ]; do sleep 0.05; done
  printf launched >"$DESK_GREETER_STATUS"
  exit 0
  ;;
crash)
  until [ -e "$FAKE/ready" ]; do sleep 0.05; done
  sleep 0.5
  kill -SEGV $$
  ;;
hyprland-quits)
  until [ -e "$FAKE/ready" ]; do sleep 0.05; done
  : >"$FAKE/quit-now"
  exec sleep 3
  ;;
kvm)
  until [ -e "$FAKE/ready" ]; do sleep 0.05; done
  until [ -e "$FAKE/kvm-done" ]; do sleep 0.1; done
  printf launched >"$DESK_GREETER_STATUS"
  exit 0
  ;;
*) exec sleep 60 ;;
esac
EOF
fake tuigreet <<'EOF'
echo "tuigreet $*" >>"$FAKE/log"
EOF
fake desk-kvm <<'EOF'
echo "desk-kvm $*" >>"$FAKE/log"
grep -c '^desk-kvm' "$FAKE/log" | grep -qx 2 && : >"$FAKE/kvm-done"
exit 0
EOF

# The scripts as Nix builds them: the variables, then the text.
{
  echo "#!$(command -v bash)"
  echo 'set -euo pipefail'
  echo "qml=/store/quickshell/greeter.qml qs_config=/store/greeter-config"
  echo "kvm=\${TEST_KVM:-} kvm_hub=\${TEST_HUB:-}"
  cat "$runner"
} >"$bin/desk-greeter-shell"
{
  echo "#!$(command -v bash)"
  echo 'set -euo pipefail'
  echo "hyprland=Hyprland hypr_config=/store/greeter-hypr host_data=/store/host-data"
  echo "shell=$bin/desk-greeter-shell kvm_hub=\${TEST_HUB:-}"
  echo 'fallback=(tuigreet --time --remember --cmd "uwsm start -e -D Hyprland hyprland.desktop")'
  echo 'export DESK_GREETER_USER=desk-user'
  cat "$wrapper"
} >"$bin/desk-greeter"
chmod +x "$bin/desk-greeter-shell" "$bin/desk-greeter"

failed=0
n=0
# Runs desk-greeter with the qs fake in `mode`; $FAKE, $rc and $log after.
case_run() { # mode [env...]
  FAKE=$work/case$((n += 1))
  mkdir -p "$FAKE/run"
  echo "$1" >"$FAKE/mode"
  shift
  rc=0
  env -i PATH="$bin:$real_path" FAKE="$FAKE" XDG_RUNTIME_DIR="$FAKE/run" "$@" \
    timeout 60 "$bin/desk-greeter" || rc=$?
  log=$(cat "$FAKE/log")
}
check() { # name, condition (a command)
  if "${@:2}"; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    sed 's/^/     /' <<<"$log"
    failed=1
  fi
}
has() { grep -q -- "$1" <<<"$log"; }
hasnt() { ! grep -q -- "$1" <<<"$log"; }
fell_back() { grep -qx 'tuigreet --time --remember --cmd uwsm start -e -D Hyprland hyprland.desktop' <<<"$log"; }

case_run launch
check "launched: exits 0 for greetd" [ "$rc" = 0 ]
check "launched: no text greeter" hasnt '^tuigreet'
check "launched: Hyprland with the greeter config and the host's data" \
  has '^Hyprland -c /store/greeter-hypr/hyprland.lua XDG_DATA_HOME=/store/host-data'
check "launched: Quickshell runs greeter.qml with the palette's config" \
  has '^qs -n -p /store/quickshell/greeter.qml XDG_CONFIG_HOME=/store/greeter-config user=desk-user'
check "launched: Hyprland is asked to exit" has '^hyprctl dispatch hl.dsp.exit()'

case_run never-ready
check "never ready (QML failed to load): the text greeter" fell_back
check "never ready: logged" has 'did not answer ready within 20 s'
check "never ready: Hyprland is asked to exit" has '^hyprctl dispatch hl.dsp.exit()'

case_run no-monitor
check "no monitor: the text greeter" fell_back
check "no monitor: the answer logged" has 'last: no monitor'

case_run crash
check "crash after ready: the text greeter" fell_back
check "crash after ready: its exit logged" has 'exited with 139, no session set'
check "crash after ready: Hyprland is asked to exit" has '^hyprctl dispatch hl.dsp.exit()'

case_run hyprland-quits
check "Hyprland ends (Ctrl+Alt+BackSpace): the text greeter" fell_back

case_run hyprland-fails
check "Hyprland fails to start: the text greeter" fell_back
check "Hyprland fails to start: its exit logged" has 'Hyprland exit 1'

FAKE=$work/case$((n += 1))
mkdir -p "$FAKE"
echo launch >"$FAKE/mode"
rc=0
env -i PATH="$bin:$real_path" FAKE="$FAKE" timeout 10 "$bin/desk-greeter" || rc=$?
log=$(cat "$FAKE/log")
check "no XDG_RUNTIME_DIR: the text greeter" fell_back
check "no XDG_RUNTIME_DIR: no Hyprland" hasnt '^Hyprland'

# greetd's SIGTERM, as after a session is set: exits 0, no text greeter.
FAKE=$work/case$((n += 1))
mkdir -p "$FAKE/run"
echo never-ready >"$FAKE/mode"
env -i PATH="$bin:$real_path" FAKE="$FAKE" XDG_RUNTIME_DIR="$FAKE/run" "$bin/desk-greeter" &
pid=$!
sleep 2
kill -TERM "$pid"
rc=0
wait "$pid" || rc=$?
log=$(cat "$FAKE/log")
check "SIGTERM: exits 0" [ "$rc" = 0 ]
check "SIGTERM: no text greeter" hasnt '^tuigreet'

# The KVM switch: the hub gone at the start, then back, then gone again.
mkdir -p "$work/sys/bus/usb/devices"
case_kvm() { # present at the start (yes/no)
  local dev=$work/sys/bus/usb/devices/5-1
  rm -rf "$dev"
  if [ "$1" = yes ]; then
    mkdir -p "$dev"
    echo 05e3 >"$dev/idVendor"
    echo 0610 >"$dev/idProduct"
  fi
}
case_kvm no
FAKE=$work/case$((n += 1))
mkdir -p "$FAKE/run"
echo kvm >"$FAKE/mode"
(
  sleep 1.5
  case_kvm yes
  sleep 3
  case_kvm no
) &
rc=0
env -i PATH="$bin:$real_path" FAKE="$FAKE" XDG_RUNTIME_DIR="$FAKE/run" DESK_GREETER_SYSFS="$work/sys" \
  TEST_KVM=desk-kvm TEST_HUB="05e3:0610 5-1" timeout 60 "$bin/desk-greeter" || rc=$?
wait
log=$(cat "$FAKE/log")
check "KVM away at the start: kvm.lua's state file is there" has '^Hyprland .* kvm-away=yes'
check "KVM back, then away: desk-kvm back, then away" \
  bash -c '[ "$(grep "^desk-kvm" "$1")" = "$(printf "desk-kvm back 05e3:0610 5-1\ndesk-kvm away 05e3:0610 5-1")" ]' _ "$FAKE/log"
check "KVM: launched, exits 0" [ "$rc" = 0 ]
case_kvm yes
case_run launch DESK_GREETER_SYSFS="$work/sys" TEST_HUB="05e3:0610 5-1"
check "KVM here at the start: no state file" has '^Hyprland .* kvm-away=no'

[ "$failed" = 0 ]
