#!/usr/bin/env bash
# Update packages/reshade-linux/default.nix to the newest ReShade tag.
# Prints "OLD NEW COMPARE_URL" when it moved, nothing when it is current.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source .github/scripts/update/lib.sh

file=packages/reshade-linux/default.nix
downloads=https://reshade.me/downloads

old=$(sed -nE 's/^  version = "([^"]+)";$/\1/p' "$file" | head -n1)
[ -n "$old" ] || { echo "no version in $file" >&2; exit 1; }
tag=$(newest_tag https://github.com/crosire/reshade)
[ -n "$tag" ] || { echo "no vX.Y.Z tag on crosire/reshade" >&2; exit 1; }
new=${tag#v}
version_lt "$old" "$new" || exit 0

hashes=()
for suffix in "" _Addon; do
  url="$downloads/ReShade_Setup_${new}${suffix}.exe"
  status=$(http_status "$url")
  [ "$status" = 200 ] || { echo "$url answered $status" >&2; exit 1; }
  hashes+=("$(prefetch "$url")")
done

# The hash line follows each installer's url line.
old_hashes=()
for suffix in "" _Addon; do
  old_hashes+=("$(grep -F -A1 "ReShade_Setup_\${version}${suffix}.exe\"" "$file" \
    | sed -nE 's/^ *hash = "([^"]+)";$/\1/p')")
done
[ -n "${old_hashes[0]}" ] && [ -n "${old_hashes[1]}" ] \
  || { echo "installer hashes not found in $file" >&2; exit 1; }

replace_literal "$file" "version = \"$old\";" "version = \"$new\";"
replace_literal "$file" "${old_hashes[0]}" "${hashes[0]}"
replace_literal "$file" "${old_hashes[1]}" "${hashes[1]}"
echo "$old $new https://github.com/crosire/reshade/compare/v$old...$tag"
