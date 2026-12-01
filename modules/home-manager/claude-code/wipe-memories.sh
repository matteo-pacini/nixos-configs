# Sourced by writeShellApplication (wipe-memories.nix), which adds the shebang
# and `set -euo pipefail`. Runs on macOS too: POSIX find and wc flags only.

usage() {
  cat <<'EOF'
Usage: claude-wipe-memories [-n|--dry-run] [-h|--help]

Removes Claude Code's auto memory: every memory directory under
${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/. Transcripts, settings and
CLAUDE.md files are left alone.

  -n, --dry-run  list each directory with its file count, remove nothing
  -h, --help     show this help
EOF
}

dry_run=0
for arg in "$@"; do
  case "$arg" in
    -n | --dry-run) dry_run=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "claude-wipe-memories: unknown argument: $arg" >&2
      usage >&2
      exit 2
      ;;
  esac
done

projects=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects
found=0
for dir in "$projects"/*/memory; do
  # An unmatched glob stays literal; -d skips it.
  [ -d "$dir" ] || continue
  found=$((found + 1))
  count=$(find "$dir" -type f | wc -l)
  # BSD wc pads the number with spaces.
  count=$((count))
  if [ "$dry_run" = 1 ]; then
    echo "$dir ($count files)"
  else
    echo "removing $dir ($count files)"
    rm -rf "$dir"
  fi
done

if [ "$found" = 0 ]; then
  echo "no memory directories in $projects"
fi
