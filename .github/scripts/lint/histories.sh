#!/usr/bin/env bash
# Usage: histories.sh BASE HEAD. Fails when HEAD changes, deletes or renames
# a WaitForUpstream recorded history that exists at the merge base of BASE
# and HEAD: the replay tests prove compatibility only with what was
# recorded, so a fixture is never rewritten, only added. MANIFEST.sha256
# may gain lines but must keep every line it had; Markdown is free.
set -euo pipefail

dir=hosts/Nexus/services/temporal-stack/wfu/tests/histories
base=$(git merge-base "$1" "$2")
head=$2
bad=0

while IFS=$'\t' read -r status path; do
  case $path in
    "$dir/MANIFEST.sha256")
      if [ "$status" = M ] && [ -z "$(comm -23 <(git show "$base:$path" | sort) <(git show "$head:$path" | sort))" ]; then
        continue
      fi
      ;;
    *.md) continue ;;
  esac
  echo "::error file=$path::recorded history changed ($status) since $base; record a new fixture instead"
  bad=1
done < <(git diff --no-renames --name-status --diff-filter=a "$base" "$head" -- "$dir")

exit $bad
