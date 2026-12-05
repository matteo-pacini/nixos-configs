#!/usr/bin/env bash
# Usage: doc-paths.sh SRC. Fails when an agent instruction file (every
# AGENTS.md) points at a repository path that does not exist: a relative
# Markdown link, or a backticked path that starts at a top-level directory of
# the repository or at the AGENTS.md's own directory (`modules/nixos/kernel.nix`,
# `tests/default.nix`). Other backticked paths are relative to some context
# (`power/power.js` in the desk's code map) and are not checked.
set -euo pipefail
cd "$1"

# Named on purpose though absent from the repository.
known=(
  modules/home-manager/herdr/lib/hosts.js            # generated per machine at build time
  modules/home-manager/desk/tests/noise-filter-conf/ # in a row about ../../nixos/desk-audio/
)

top=$(find . -mindepth 1 -maxdepth 1 -type d -not -name '.git' -printf '%f\n' | paste -sd'|')
top=${top//./\\.}

bad=0
while IFS= read -r -d '' f; do
  f=${f#./}
  d=$(dirname "$f")
  while IFS= read -r p; do
    [ -e "$p" ] || [ -e "$d/$p" ] || [[ " ${known[*]} " == *" $d/$p "* ]] || {
      echo "$f: \`$p\` does not exist" >&2
      bad=1
    }
  done < <(grep -oE '`[^` ]+`' "$f" | tr -d '`' \
    | grep -E "^($top)(/[A-Za-z0-9_.-]+)+/?$" | sort -u || true)
  while IFS= read -r p; do
    [ -e "$d/$p" ] || {
      echo "$f: link ($p) does not exist" >&2
      bad=1
    }
  done < <(grep -oE '\]\([^)#: ]+' "$f" | sed 's/^](//' | sort -u || true)
done < <(find . -name AGENTS.md -not -path './.git/*' -print0)
exit "$bad"
