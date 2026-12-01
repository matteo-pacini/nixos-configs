#!/usr/bin/env bash
# Tests for claude-wipe-memories against a fake Claude config directory.
# Usage: run.sh <claude-wipe-memories binary>   (needs bash and coreutils)
set -euo pipefail

wipe=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failed=0
check() { # name expected actual
  if [ "$2" == "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/     /' || true
    failed=1
  fi
}
run() { # args...; output (stdout and stderr) in $out, status in $rc
  rc=0
  out=$("$wipe" "$@" 2>&1) || rc=$?
}
# Every file under $1, relative to it, sorted.
tree() { (cd "$1" && find . -type f | sort); }

# Two projects with memory, one without; everything else Claude Code keeps.
populate() { # config dir
  mkdir -p "$1/projects/-a/memory/sub" "$1/projects/-b/memory" "$1/projects/-c"
  touch "$1/projects/-a/memory/MEMORY.md" "$1/projects/-a/memory/one.md" \
    "$1/projects/-a/memory/sub/two.md" "$1/projects/-b/memory/MEMORY.md" \
    "$1/projects/-a/session.jsonl" "$1/projects/-c/session.jsonl" \
    "$1/settings.json" "$1/CLAUDE.md"
}
kept="./CLAUDE.md
./projects/-a/session.jsonl
./projects/-c/session.jsonl
./settings.json"

export HOME=$work/home
unset CLAUDE_CONFIG_DIR
populate "$HOME/.claude"
before=$(tree "$HOME/.claude")

run --help
check "--help: usage, exit 0" "0 Usage: claude-wipe-memories [-n|--dry-run] [-h|--help]" "$rc $(head -n 1 <<<"$out")"

run --bogus
check "unknown argument: exit 2, nothing removed" "2 claude-wipe-memories: unknown argument: --bogus
$before" "$rc $(head -n 1 <<<"$out")
$(tree "$HOME/.claude")"

run --dry-run
check "--dry-run: lists each directory with its file count, removes nothing" "0 $HOME/.claude/projects/-a/memory (3 files)
$HOME/.claude/projects/-b/memory (1 files)
$before" "$rc $out
$(tree "$HOME/.claude")"

run -n
check "-n is --dry-run" "0 $HOME/.claude/projects/-a/memory (3 files)
$HOME/.claude/projects/-b/memory (1 files)" "$rc $out"

run
check "no flags: says and removes only the memory directories" "0 removing $HOME/.claude/projects/-a/memory (3 files)
removing $HOME/.claude/projects/-b/memory (1 files)
$kept" "$rc $out
$(tree "$HOME/.claude")"
check "no memory directory left" "" "$(cd "$HOME/.claude" && find . -name memory)"

run
check "nothing to remove: says so, exit 0" "0 no memory directories in $HOME/.claude/projects" "$rc $out"

rm -rf "$HOME/.claude"
run
check "no ~/.claude at all: exit 0" "0 no memory directories in $HOME/.claude/projects" "$rc $out"

populate "$HOME/.claude"
export CLAUDE_CONFIG_DIR=$work/elsewhere
populate "$CLAUDE_CONFIG_DIR"
run
check "CLAUDE_CONFIG_DIR: wipes there, leaves ~/.claude alone" "0 removing $CLAUDE_CONFIG_DIR/projects/-a/memory (3 files)
removing $CLAUDE_CONFIG_DIR/projects/-b/memory (1 files)
$kept
$before" "$rc $out
$(tree "$CLAUDE_CONFIG_DIR")
$(tree "$HOME/.claude")"

exit "$failed"
