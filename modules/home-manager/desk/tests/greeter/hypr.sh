#!/usr/bin/env bash
# The login screen's Hyprland config laid out as desk-greeter installs it
# (modules/nixos/desk-greeter/default.nix: hyprland.lua beside copies of
# user/hypr's monitors.lua, input.lua, internal.lua, kvm.lua and lock.lua,
# and a host's login-screen host.lua, host-lua.nix's, under
# $XDG_DATA_HOME/desk/hypr), through
# Hyprland --verify-config. Then faults planted in copies, which must fail,
# and the binds and commands it has, which must be only the one way out.
# Usage: hypr.sh <Hyprland> <greeter hyprland.lua> <user dir> <host.lua>
#   (needs bash, coreutils, grep and sed on PATH)
set -euo pipefail

hyprland=$1 entry=$2 user=$3 hostlua=$4
work=$(mktemp -d)
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
export HOME=$work/home XDG_CONFIG_HOME=$work/config XDG_DATA_HOME=$work/share \
  XDG_RUNTIME_DIR=$work/run
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME/desk/hypr" "$XDG_RUNTIME_DIR" "$work/greeter"
cp "$entry" "$work/greeter/hyprland.lua"
for f in monitors input internal kvm lock; do
  cp "$user/hypr/$f.lua" "$work/greeter/"
done
cp "$hostlua" "$XDG_DATA_HOME/desk/hypr/host.lua"
chmod -R u+w "$work"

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
verify() { # the parsing result in $out, status in $rc
  rc=0
  out=$("$hyprland" --verify-config -c "$work/greeter/hyprland.lua" 2>&1) || rc=$?
  out=$(sed -n '/Config parsing result:/,$p' <<<"$out" | grep -v 'Config parsing result:\|^$' || true)
}

verify
check "the login screen's hyprland.lua (with everything it requires)" "0 config ok" "$rc $out"

# Each file it requires, and host.lua, is loaded: an error planted in each
# fails the check. internal.lua and kvm.lua only for a host.lua that names a
# built-in panel or a KVM switch (monitors.lua).
files=(greeter/monitors.lua greeter/input.lua share/desk/hypr/host.lua)
grep -q '^    internal = ' "$hostlua" && files+=(greeter/internal.lua)
grep -q '^    kvm = ' "$hostlua" && files+=(greeter/kvm.lua)
for f in "${files[@]}"; do
  cp "$work/$f" "$work/saved.lua"
  sed -i '1i error("planted")' "$work/$f"
  verify
  check "it loads $f" "1 1" "$rc $(grep -c "$(basename "$f"):[0-9]*: planted" <<<"$out")"
  cp "$work/saved.lua" "$work/$f"
done
cp "$work/greeter/hyprland.lua" "$work/saved.lua"
echo 'hl.bind("CTRL + ALT + BackSpcae", hl.dsp.exit())' >>"$work/greeter/hyprland.lua"
verify
check "a misspelt key name fails the check" "1 1" "$rc $(grep -c 'Unknown key: BackSpcae' <<<"$out")"
cp "$work/saved.lua" "$work/greeter/hyprland.lua"

# One way out and nothing else: the only bind not on the lid switch
# (internal.lua's) is Ctrl+Alt+BackSpace to exit, and the only commands are
# desk-greeter-shell and internal.lua's lock, which runs only with lidLock,
# which the login screen's host.lua does not set.
lua=$(cat "$work"/greeter/*.lua)
check "binds other than the lid switch's" 'hl.bind("CTRL + ALT + BackSpace", hl.dsp.exit())' \
  "$(grep -o 'hl\.bind(.*' <<<"$lua" | grep -v '"switch:' || true)"
check "commands started" "$(printf '%s\n' '        hl.exec_cmd(shell)' '                    hl.dispatch(hl.dsp.exec_cmd(LOCK))')" \
  "$(grep -h 'exec_cmd' "$work/greeter/hyprland.lua" "$work/greeter/internal.lua" || true)"
check "the other files start nothing" "" \
  "$(cat "$work"/greeter/{monitors,input,kvm,lock}.lua | grep 'exec_cmd' || true)"
check "internal.lua's lock only with lidLock" 1 \
  "$(grep -c 'if state and lidLock and' "$work/greeter/internal.lua")"
check "host.lua sets no lidLock" "" "$(grep 'lidLock' "$XDG_DATA_HOME/desk/hypr/host.lua" || true)"

[ "$failed" = 0 ]
