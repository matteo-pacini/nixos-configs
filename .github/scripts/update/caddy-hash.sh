#!/usr/bin/env bash
# Recompute the hash of Caddy's source-with-plugins in hosts/Nexus/services/caddy.nix
# and write it if it differs. Prints "unchanged <hash>" or "changed <old> <new>".
#
# The derivation's name carries only the Caddy version and the plugin list, so
# with the old hash any store or cache can hand back a stale output. A fake
# hash gives a path nothing has, which forces a real build.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source .github/scripts/update/lib.sh

file=hosts/Nexus/services/caddy.nix
attr=".#nixosConfigurations.Nexus.config.services.caddy.package.src"
fake="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="

old=$(nix eval --raw "$attr.outputHash")
backup=$(mktemp)
cp "$file" "$backup"
trap 'cp "$backup" "$file"; rm -f "$backup"' EXIT

replace_literal "$file" "$old" "$fake"
log=$(nix build --no-link -L "$attr" 2>&1) && {
  echo "build with a fake hash succeeded, expected a mismatch" >&2
  exit 1
}
new=$(sed -nE 's/^ *got: *(sha256-[A-Za-z0-9+/=]+).*/\1/p' <<<"$log" | tail -n1)
if [ -z "$new" ]; then
  printf '%s\n' "$log" | tail -n 30 >&2
  echo "no 'got:' hash in the build output" >&2
  exit 1
fi

cp "$backup" "$file"
trap - EXIT
rm -f "$backup"
if [ "$new" = "$old" ]; then
  echo "unchanged $old"
else
  replace_literal "$file" "$old" "$new"
  echo "changed $old $new"
fi
