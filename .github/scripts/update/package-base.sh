#!/usr/bin/env bash
# Decide which branch the package-updates PR builds on this run.
# Usage: package-base.sh EVENT [HEAD_SHA]
#   EVENT: schedule, workflow_dispatch (lock PR pushed nothing this run),
#          workflow_run (lock PR's pr-build succeeded on HEAD_SHA), or
#          pull_request (lock PR merged).
# Prints "BRANCH SHA", or nothing when the package PR must wait this run.
# The lock PR's toplevels reach atticus only at the end of its pr-build, so the
# package PR, whose "old" build is the lock PR's head, is pushed only after a
# successful pr-build on that head. Needs GH_TOKEN and GITHUB_REPOSITORY.
set -euo pipefail

event=$1
head_sha=${2:-}
lock=automated/flake-update
remote="https://github.com/$GITHUB_REPOSITORY"

tip() {
  git ls-remote "$remote" "refs/heads/$1" | cut -f1
}

case $event in
  pull_request)
    echo "master $(tip master)"
    ;;
  workflow_run)
    sha=$(tip "$lock")
    if [ "$sha" = "$head_sha" ]; then
      echo "$lock $sha"
    else
      echo "$lock is at ${sha:-nothing}, not $head_sha: a newer pr-build run decides" >&2
    fi
    ;;
  schedule | workflow_dispatch)
    open=$(gh pr list --repo "$GITHUB_REPOSITORY" --head "$lock" --base master --state open \
      --json number --jq length)
    if [ "$open" = 0 ]; then
      echo "master $(tip master)"
      exit 0
    fi
    sha=$(tip "$lock")
    conclusion=$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/pr-build.yml/runs?head_sha=$sha&event=pull_request" \
      --jq '.workflow_runs[0].conclusion // "none"')
    if [ "$conclusion" = success ]; then
      echo "$lock $sha"
    else
      echo "pr-build on $lock $sha: $conclusion; the workflow_run trigger takes over" >&2
    fi
    ;;
  *)
    echo "unknown event $event" >&2
    exit 1
    ;;
esac
