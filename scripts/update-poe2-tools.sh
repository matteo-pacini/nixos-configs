#!/usr/bin/env nix-shell
#!nix-shell -i bash -p curl jq gnused
# Bump the POE2 tool derivations to their latest GitHub releases.
#   ./scripts/update-poe2-tools.sh

set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

# Exiled Exchange 2 (source build: nix-update moves the src hash and both npmDepsHash)
EE2_RESULT="$(.github/scripts/update/nix-update.sh exiled-exchange-2 --subpackage renderer)"
if [[ -z "$EE2_RESULT" ]]; then
    echo "exiled-exchange-2 is up-to-date"
else
    read -r EE2_OLD EE2_NEW _ <<<"$EE2_RESULT"
    echo "Updated exiled-exchange-2 from $EE2_OLD to $EE2_NEW"
fi

# Path of Building (PoE2) (tag tarball, fetchFromGitHub -> unpacked hash)
POB2_FILE="packages/path-of-building-poe2.nix"
POB2_LATEST_VER="$(curl --fail -s ${GITHUB_TOKEN:+-u ":$GITHUB_TOKEN"} "https://api.github.com/repos/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/latest" | jq -r '.tag_name' | sed 's/^v//')"
POB2_CURRENT_VER="$(grep -oP 'version = "\K[^"]+' "$POB2_FILE")"

if [[ "$POB2_LATEST_VER" == "$POB2_CURRENT_VER" ]]; then
    echo "path-of-building-poe2 is up-to-date ($POB2_CURRENT_VER)"
else
    echo "Updating path-of-building-poe2 from $POB2_CURRENT_VER to $POB2_LATEST_VER"
    POB2_URL="https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/archive/refs/tags/v${POB2_LATEST_VER}.tar.gz"
    POB2_HASH="$(nix-hash --to-sri --type sha256 "$(nix-prefetch-url --unpack --type sha256 "$POB2_URL")")"
    sed -i "s#version = \".*\";#version = \"$POB2_LATEST_VER\";#g" "$POB2_FILE"
    sed -i "s#hash = \".*\"#hash = \"$POB2_HASH\"#g" "$POB2_FILE"
    echo "Updated path-of-building-poe2 to $POB2_LATEST_VER"
fi
