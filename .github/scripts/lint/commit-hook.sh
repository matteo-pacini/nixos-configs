#!/usr/bin/env bash
# Claude Code PostToolUse hook (.claude/settings.json): after a Bash call that
# ran `git commit`, lints the commit HEAD with commits.sh and, on failure,
# exits 2 so the agent sees why and amends it. CI runs the same lint on PRs.
set -uo pipefail

# The first "command" in the payload is tool_input's; jq is not assumed.
cmd=$(grep -o '"command":"[^"]*' | head -n 1)
[[ $cmd == *"git commit"* ]] || exit 0

cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
git rev-parse -q --verify HEAD~1 >/dev/null || exit 0
if ! out=$(bash .github/scripts/lint/commits.sh HEAD~1 HEAD matteo-pacini/nixos-configs 2>&1); then
  echo "$out" >&2
  echo "Amend the commit message (git commit --amend)." >&2
  exit 2
fi
