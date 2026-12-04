#!/usr/bin/env bash
# Update one attribute of packages/default.nix with nix-update.
# Usage: nix-update.sh ATTR [NIX_UPDATE_ARG...]; the extra args go to nix-update.
# Edits the package's file in place. If it moved, prints "OLD NEW COMPARE_URL"
# on stdout; prints nothing when it is current.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source .github/scripts/update/lib.sh

attr=$1
shift

state() {
  # shellcheck disable=SC2016 # Nix interpolation, not shell
  nix eval --raw -f packages/default.nix "$attr" \
    --apply 'p: "${p.version} ${p.src.outputHash} ${builtins.head p.src.urls}"'
}

# Owner/repo and tag from a GitHub release asset or tag tarball URL.
repo_tag() {
  sed -nE \
    -e 's#^https://github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/.*#\1 \2#p' \
    -e 's#^https://github\.com/([^/]+/[^/]+)/archive/refs/tags/(.+)\.tar\.gz$#\1 \2#p' \
    <<<"$1"
}

read -r old_version old_hash old_url <<<"$(state)"
tool nix-update nix-update -f packages/default.nix "$attr" "$@" >&2
read -r new_version new_hash new_url <<<"$(state)"

[ "$old_version $old_hash" = "$new_version $new_hash" ] && exit 0

read -r repo old_tag <<<"$(repo_tag "$old_url")"
read -r _ new_tag <<<"$(repo_tag "$new_url")"
if [ -n "${repo:-}" ] && [ -n "${old_tag:-}" ] && [ -n "${new_tag:-}" ]; then
  compare="https://github.com/$repo/compare/$old_tag...$new_tag"
else
  compare=unknown
fi
echo "$old_version $new_version $compare"
