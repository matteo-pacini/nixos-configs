# shellcheck shell=bash
# Helpers sourced by the scripts in this directory. Run them from the repo root.

# Run a tool from the nixpkgs locked in flake.lock.
tool() {
  local name=$1
  shift
  nix shell --inputs-from . "nixpkgs#$name" -c "$@"
}

jq() {
  tool jq jq "$@"
}

# Newest `vX.Y.Z` tag of a git remote, without the API.
newest_tag() {
  git ls-remote --tags --refs "$1" | sed 's#.*refs/tags/##' | grep -E '^v[0-9.]+$' | sort -V | tail -n1
}

# True when version $1 is strictly older than $2.
version_lt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

http_status() {
  curl -sSL -o /dev/null -I -w '%{http_code}' "$1" || true
}

# SRI hash of a URL's content.
prefetch() {
  nix store prefetch-file --json "$1" | jq -r .hash
}

# Replace every literal occurrence of $2 with $3 in file $1; fails if $2 is absent.
replace_literal() {
  local file=$1 old=$2 new=$3 content
  content=$(<"$file")
  [[ $content == *"$old"* ]] || { echo "$old not found in $file" >&2; return 1; }
  printf '%s\n' "${content//"$old"/"$new"}" >"$file"
}
