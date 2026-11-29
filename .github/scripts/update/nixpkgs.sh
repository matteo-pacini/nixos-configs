#!/usr/bin/env bash
# Weekly lock update: `nix flake update`, then the Caddy plugin hash.
# Usage: nixpkgs.sh OUTDIR. Writes OUTDIR/body.md (PR body, without the
# report) and OUTDIR/summary.md (failure logs for the step summary).
# Only `nix flake update` failing fails the script; a Caddy failure is
# reported in the body and leaves caddy.nix as it was.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

out=$1
mkdir -p "$out"
: >"$out/summary.md"

nix flake update 2>&1 | tee "$out/flake-update.log"

if caddy=$(.github/scripts/update/caddy-hash.sh 2>"$out/caddy.log"); then
  read -r state old new <<<"$caddy"
  if [ "$state" = changed ]; then
    caddy_line="Caddy plugin hash changed: \`$old\` -> \`$new\`."
  else
    caddy_line="Caddy plugin hash unchanged (\`$old\`, rebuilt from scratch)."
  fi
else
  caddy_line="**Caddy plugin hash check failed**; \`caddy.nix\` is unchanged. Log in the run's step summary."
  {
    echo "### Caddy hash: last lines"
    echo '```'
    tail -n 40 "$out/caddy.log"
    echo '```'
  } >>"$out/summary.md"
fi

{
  echo "## Flake inputs updated"
  echo
  echo "Automated weekly \`nix flake update\`."
  echo
  echo '```'
  grep -v '^warning:' "$out/flake-update.log" || true
  echo '```'
  echo
  echo "$caddy_line"
} >"$out/body.md"
