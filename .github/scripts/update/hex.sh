#!/usr/bin/env bash
# Move the hex flake input to the newest vX.Y.Z tag and update the macOS
# release hash in packages/hex-darwin.nix. Edits flake.nix, flake.lock and
# that file. Prints "OLD NEW COMPARE_URL" when it moved, nothing when current.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source .github/scripts/update/lib.sh

repo=anomalyco/hex
darwin=packages/hex-darwin.nix

old_tag=$(sed -nE "s#^ *hex\.url = \"github:$repo/(v[0-9.]+)\";\$#\1#p" flake.nix)
[ -n "$old_tag" ] || { echo "no tag-pinned hex.url in flake.nix" >&2; exit 1; }
tag=$(newest_tag "https://github.com/$repo")
[ -n "$tag" ] || { echo "no vX.Y.Z tag on $repo" >&2; exit 1; }
old=${old_tag#v}
new=${tag#v}
version_lt "$old" "$new" || exit 0

zip="https://github.com/$repo/releases/download/$tag/hex-$new-macos-arm64.zip"
status=$(http_status "$zip")
[ "$status" = 200 ] || { echo "$zip answered $status" >&2; exit 1; }

# modules/home-manager/hex.nix builds the zip URL from this version.
cargo=$(mktemp)
trap 'rm -f "$cargo"' EXIT
curl -fsSL -o "$cargo" "https://raw.githubusercontent.com/$repo/$tag/Cargo.toml"
cargo_version=$(nix eval --raw --impure --expr \
  "(builtins.fromTOML (builtins.readFile $cargo)).package.version")
[ "$cargo_version" = "$new" ] \
  || { echo "Cargo.toml at $tag says $cargo_version" >&2; exit 1; }

old_hash=$(sed -nE 's/^ *hash = "([^"]+)";$/\1/p' "$darwin")
[ -n "$old_hash" ] || { echo "no hash in $darwin" >&2; exit 1; }
new_hash=$(prefetch "$zip")

replace_literal flake.nix "github:$repo/$old_tag\"" "github:$repo/$tag\""
nix flake update hex >&2
replace_literal "$darwin" "$old_hash" "$new_hash"
echo "$old $new https://github.com/$repo/compare/$old_tag...$tag"
