#!/usr/bin/env bash
# Usage: readme-options.sh OPTION_PATHS README_MD. OPTION_PATHS lists every
# custom.desk option, one dotted path per line relative to custom.desk
# (`power.presets`, `monitors.*.mode`). Fails when one is not documented in
# README_MD: covered by a row of its "Per-host data" table (`power.{low,critical}`
# names power.low and power.critical; `system.*` and `monitors` cover what is
# under them), or named in backticks anywhere (`power.presets` or
# `custom.desk.power.presets`).
set -euo pipefail

rows=$(awk '/^## Per-host data/ { on = 1; next } /^## / { on = 0 } on' "$2" \
  | grep -oE '^\| `[^`]+`' | sed -E 's/^\| `//; s/`$//' \
  | while read -r e; do
    if [[ $e =~ ^(.*)\{([^}]*)\}(.*)$ ]]; then
      IFS=, read -ra parts <<<"${BASH_REMATCH[2]}"
      for p in "${parts[@]}"; do echo "${BASH_REMATCH[1]}$p${BASH_REMATCH[3]}"; done
    else
      echo "$e"
    fi
  done)

missing=0
while read -r opt; do
  [ -n "$opt" ] || continue
  covered=0
  while read -r row; do
    row=${row%.\*}
    if [ "$opt" = "$row" ] || [[ $opt == "$row".* ]]; then covered=1; break; fi
  done <<<"$rows"
  if [ $covered = 0 ] && ! grep -qF -e "\`$opt\`" -e "\`custom.desk.$opt\`" "$2"; then
    echo "custom.desk.$opt is not documented in the desk README: add it to \"Per-host data\"" >&2
    missing=1
  fi
done <"$1"
exit "$missing"
