#!/usr/bin/env bash
# Compare what this working tree evaluates to against another commit.
#
# Usage: scripts/eval-gate.sh [--content] [--jobs N] <base-ref>
#
# Default (strict) mode compares derivation paths:
#   - the toplevel of every nixosConfigurations and darwinConfigurations entry
#     (Darwin with system.configurationRevision pinned, since it embeds the
#     git revision; InstallerISO with --impure and a dummy ATTIC_NETRC_FILE);
#   - every flake check on every system;
#   - every app's program and every formatter.
# --content compares what the configurations contain instead, for changes
# that only reorder lists: sorted environment.systemPackages names, sorted
# home.packages names per Home Manager user, and the attribute names of
# systemd.services, launchd.agents/daemons, programs.ssh.knownHosts and each
# user's systemd.user.services / launchd.agents. Rendered files are not
# compared; diff those by hand for the files a change touches.
#
# The working tree is evaluated as a flake, so untracked files are invisible
# to it (a warning lists untracked .nix files). <base-ref> is checked out in
# a temporary worktree. Its results are cached under
# ${XDG_CACHE_HOME:-~/.cache}/eval-gate, keyed by commit, mode and the hash
# of this script.
#
# Prints a diff (base on the left) and exits 0 only if nothing differs and
# nothing failed to evaluate.
set -euo pipefail

mode=strict
jobs=4
while [ $# -gt 0 ]; do
  case "$1" in
    --content) mode=content; shift ;;
    --jobs) jobs="$2"; shift 2 ;;
    -h | --help) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[ $# -eq 1 ] || { echo "usage: $0 [--content] [--jobs N] <base-ref>" >&2; exit 2; }

root=$(git rev-parse --show-toplevel)
base_sha=$(git -C "$root" rev-parse --verify "$1^{commit}")
script_hash=$(sha256sum "$0" | cut -c1-16)
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/eval-gate"
cache="$cache_dir/$base_sha-$mode-$script_hash.txt"

tmp=$(mktemp -d)
base_tree=""
cleanup() {
  if [ -n "$base_tree" ]; then git -C "$root" worktree remove --force "$base_tree" || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT

untracked=$(git -C "$root" status --porcelain --untracked-files=all | sed -n 's/^?? //p' | grep '\.nix$' || true)
if [ -n "$untracked" ]; then
  echo "warning: untracked .nix files are invisible to the flake (git add them):" >&2
  printf '  %s\n' $untracked >&2
fi

# InstallerISO reads it at eval time; its content only has to be stable.
netrc="$tmp/netrc"
echo "machine gate.invalid password gate" >"$netrc"
export ATTIC_NETRC_FILE="$netrc"

# Nix functions applied to one output each. Every one prints lines of
# "<what> <name> <value>".
pin='c: (c.extendModules { modules = [ { system.configurationRevision = c.pkgs.lib.mkForce "eval-gate"; } ]; })'
lines='prefix: attrs: builtins.concatStringsSep "" (map (k: "${prefix} ${k} ${attrs.${k}}\n") (builtins.attrNames attrs))'
apply_toplevel="h: c: \"toplevel \${h} \${c.config.system.build.toplevel.drvPath}\\n\""
apply_checks="s: cs: ($lines) \"check\" (builtins.mapAttrs (n: d: d.drvPath) (builtins.listToAttrs (map (n: { name = \"\${s}.\${n}\"; value = cs.\${n}; }) (builtins.attrNames cs))))"
apply_apps="as: builtins.concatStringsSep \"\" (map (s: ($lines) \"app\" (builtins.listToAttrs (map (n: { name = \"\${s}.\${n}\"; value = as.\${s}.\${n}.program; }) (builtins.attrNames as.\${s})))) (builtins.attrNames as))"
apply_formatter="fs: ($lines) \"formatter\" (builtins.mapAttrs (s: f: f.drvPath) fs)"
# One line per element, so a diff shows exactly what moved in or out.
apply_content='h: c:
  let
    config = c.config;
    each = what: xs: builtins.concatStringsSep "" (map (x: "content ${h} ${what} ${x}\n") (builtins.sort builtins.lessThan xs));
    pname = p: p.name or "<unnamed>";
    names = a: builtins.attrNames (a);
    users = config.home-manager.users or { };
    user = u: hc:
      each "hm.${u}.home.packages" (map pname hc.home.packages)
      + each "hm.${u}.systemd.user.services" (names (hc.systemd.user.services or { }))
      + each "hm.${u}.launchd.agents" (names (hc.launchd.agents or { }));
  in
  each "systemPackages" (map pname config.environment.systemPackages)
  + each "systemd.services" (names (config.systemd.services or { }))
  + each "launchd.agents" (names (config.launchd.agents or { }))
  + each "launchd.daemons" (names (config.launchd.daemons or { }))
  + each "programs.ssh.knownHosts" (names config.programs.ssh.knownHosts)
  + builtins.concatStringsSep "" (map (u: user u users.${u}) (builtins.attrNames users))'

# eval_item <flake dir> <item> : prints the item's lines, or one ERROR line.
eval_item() {
  local dir="$1" item="$2" kind="${2%%:*}" name="${2#*:}" log
  log="$tmp/log.$(echo "$dir $item" | sha256sum | cut -c1-12)"
  local -a cmd impure=()
  # Only InstallerISO needs it (see hosts/InstallerISO): impure evaluation of
  # NightSprings-NixOS reads /boot/vendorfw.
  [ "$name" = InstallerISO ] && impure=(--impure)
  case "$kind" in
    nixos) cmd=("${impure[@]}" "$dir#nixosConfigurations.\"$name\"" --apply "($apply_toplevel) \"$name\"") ;;
    darwin) cmd=("$dir#darwinConfigurations.\"$name\"" --apply "c: (($apply_toplevel) \"$name\") (($pin) c)") ;;
    content-nixos) cmd=("${impure[@]}" "$dir#nixosConfigurations.\"$name\"" --apply "($apply_content) \"$name\"") ;;
    content-darwin) cmd=("$dir#darwinConfigurations.\"$name\"" --apply "c: (($apply_content) \"$name\") (($pin) c)") ;;
    checks) cmd=("$dir#checks.\"$name\"" --apply "($apply_checks) \"$name\"") ;;
    apps) cmd=("$dir#apps" --apply "$apply_apps") ;;
    formatter) cmd=("$dir#formatter" --apply "$apply_formatter") ;;
  esac
  if ! nix eval --raw "${cmd[@]}" 2>"$log"; then
    echo "ERROR $item $(grep -E 'error: .+' "$log" | tail -n1 | sed 's/^ *//' || true)"
    sed 's/^/  | /' "$log" | tail -n 20 >&2
  fi
}
export -f eval_item
export tmp pin lines apply_toplevel apply_checks apply_apps apply_formatter apply_content

# items <flake dir> : what to evaluate, one per line.
names='a: builtins.concatStringsSep "\n" (builtins.attrNames a)'
items() {
  local dir="$1" n
  for n in $(nix eval --raw "$dir#nixosConfigurations" --apply "$names"); do
    echo "$([ "$mode" = content ] && echo content-)nixos:$n"
  done
  for n in $(nix eval --raw "$dir#darwinConfigurations" --apply "$names"); do
    echo "$([ "$mode" = content ] && echo content-)darwin:$n"
  done
  if [ "$mode" = strict ]; then
    for n in $(nix eval --raw "$dir#checks" --apply "$names"); do
      echo "checks:$n"
    done
    echo apps:
    echo formatter:
  fi
}

# run <flake dir> <out file>
run() {
  local dir="$1" out="$2"
  items "$dir" | xargs -P "$jobs" -I{} bash -c 'eval_item "$0" "$1"' "$dir" {} | LC_ALL=C sort >"$out"
}

if [ -f "$cache" ]; then
  echo "base $base_sha: cached ($cache)" >&2
  cp "$cache" "$tmp/base.txt"
else
  base_tree="$tmp/base"
  git -C "$root" worktree add --quiet --detach "$base_tree" "$base_sha"
  echo "base $base_sha: evaluating ($mode)" >&2
  run "$base_tree" "$tmp/base.txt"
  git -C "$root" worktree remove --force "$base_tree"
  base_tree=""
  if ! grep -q '^ERROR ' "$tmp/base.txt"; then
    mkdir -p "$cache_dir"
    cp "$tmp/base.txt" "$cache"
  fi
fi

echo "working tree $root: evaluating ($mode)" >&2
run "$root" "$tmp/head.txt"

status=0
grep '^ERROR ' "$tmp/base.txt" | sed 's/^/base: /' >&2 && status=1
grep '^ERROR ' "$tmp/head.txt" | sed 's/^/working tree: /' >&2 && status=1
diff -u --label "base $base_sha" --label "working tree" "$tmp/base.txt" "$tmp/head.txt" || status=1
if [ $status -eq 0 ]; then
  echo "identical: $(wc -l <"$tmp/head.txt") lines ($mode)" >&2
else
  echo "DIFFERENT ($mode)" >&2
fi
exit $status
