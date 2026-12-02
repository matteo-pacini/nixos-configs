#!/usr/bin/env bash
# Run every package updater in turn, one commit per updater that moved
# something. Usage: packages.sh OUTDIR, on a clean tree. Writes OUTDIR/body.md
# (PR body, without the report) and OUTDIR/summary.md (failure logs).
# A failing updater is undone (`git reset --hard` to the previous commit),
# listed in the body, and the rest still run.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

out=$1
dir=.github/scripts/update
mkdir -p "$out"
: >"$out/summary.md"

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "packages.sh resets the tree on failure: commit or stash first" >&2
  exit 1
fi

updaters=(
  maicord exiled-exchange-2 path-of-building-poe2
  webhook-conversation petlibro metron calendar-card-pro zp-cards
  reshade-linux hex openmono-nerd
)
rows=()
failed=()
patch_note=

for name in "${updaters[@]}"; do
  case $name in
    reshade-linux) cmd=("$dir/reshade.sh") ;;
    hex) cmd=("$dir/hex.sh") ;;
    *) cmd=("$dir/nix-update.sh" "$name") ;;
  esac
  case $name in
    maicord | exiled-exchange-2 | path-of-building-poe2 | reshade-linux) scope=brightfalls ;;
    hex) scope=hex ;;
    openmono-nerd) scope=desk ;;
    *) scope=nexus ;;
  esac

  echo "::group::$name"
  status=0
  result=$("${cmd[@]}" 2>"$out/$name.log") || status=$?
  cat "$out/$name.log" >&2
  if [ "$status" = 0 ]; then
    if [ -n "$result" ] && ! git diff --quiet; then
      read -r old new compare <<<"$result"
      git commit -q -a -m "chore($scope): $name $old -> $new"
      rows+=("| $name | $old -> $new | $compare |")
      if [ "$name" = webhook-conversation ]; then
        patch_note="webhook-conversation moved: check that \`hosts/Nexus/services/home-assistant/patches/webhook-conversation-stream-errors.patch\` is still needed and still right."
      fi
    else
      git reset -q --hard HEAD
    fi
  else
    git reset -q --hard HEAD
    failed+=("$name")
    {
      echo "### $name: last lines"
      echo '```'
      tail -n 40 "$out/$name.log"
      echo '```'
    } >>"$out/summary.md"
  fi
  echo "::endgroup::"
done

{
  echo "## Package updates"
  echo
  if [ "${#rows[@]}" -gt 0 ]; then
    echo "| Package | Version | Compare |"
    echo "|---|---|---|"
    printf '%s\n' "${rows[@]}"
  else
    echo "No package moved."
  fi
  if [ -n "$patch_note" ]; then
    echo
    echo "$patch_note"
  fi
  echo
  if [ "${#failed[@]}" -gt 0 ]; then
    echo "**Failed updaters** (left unchanged, logs in the run's step summary): ${failed[*]}"
  else
    echo "No updater failed."
  fi
} >"$out/body.md"
