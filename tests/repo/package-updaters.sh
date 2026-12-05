#!/usr/bin/env bash
# Usage: package-updaters.sh SRC. Fails unless every hand-pinned package in
# packages/default.nix is in the updaters list of
# .github/scripts/update/packages.sh, so the weekly update PR bumps it.
set -euo pipefail
cd "$1"

pinned=$(sed -nE 's/^  ([A-Za-z0-9_-]+) = pkgs\.callPackage .*/\1/p' packages/default.nix)
listed=$(sed -n '/^updaters=(/,/^)/p' .github/scripts/update/packages.sh | tr -s ' ()' '\n')

bad=0
for name in $pinned; do
  if ! grep -qx "$name" <<<"$listed"; then
    echo "packages/default.nix: $name is not in the updaters list of .github/scripts/update/packages.sh (add it there with its commit scope)" >&2
    bad=1
  fi
done
exit "$bad"
