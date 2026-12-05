#!/usr/bin/env bash
# Usage: commits.sh BASE HEAD [REPO]. Fails on a non-merge commit in BASE..HEAD
# whose subject is not `type(scope): summary` (or a `Revert "…"` from
# git revert), and on a closing keyword before an issue or PR ref of another
# repository than REPO (owner/name, default $GITHUB_REPOSITORY) in any commit
# message or in $PR_BODY when set. GitHub closes such a ref when the commit
# reaches the default branch or the PR merges; refs in backticks are ignored.
set -euo pipefail

base=$1 head=$2 own=${3:-${GITHUB_REPOSITORY:-}}
subject_re='^(feat|fix|chore|docs|refactor|test|ci|perf|style|build|revert)(\([a-z0-9._/, -]+\))?!?: [^ ]'
ref='([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+|https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(issues|pull)/[0-9]+)'
closing="(^|[^A-Za-z0-9_])(close|closes|closed|fix|fixes|fixed|resolve|resolves|resolved):?[[:space:]]+$ref"

bad=0

# Prints each closing-keyword ref to a repository other than $own in stdin.
foreign_closes() {
  sed 's/`[^`]*`//g' | grep -oiE "$closing" | grep -oE "$ref" | while read -r r; do
    repo=$(sed -E 's#^https://github\.com/([^/]+/[^/]+)/.*#\1#; s/#[0-9]+$//' <<<"$r")
    [ "${repo,,}" = "${own,,}" ] || echo "$r"
  done
}

while read -r sha; do
  subject=$(git log -1 --format=%s "$sha")
  if ! [[ $subject =~ $subject_re || $subject =~ ^Revert\ \".+\"$ ]]; then
    echo "${sha:0:12}: subject is not 'type(scope): summary': $subject" >&2
    bad=1
  fi
  for r in $(git log -1 --format=%B "$sha" | foreign_closes); do
    echo "${sha:0:12}: closing keyword before $r would close it; write 'waits on $r' or put it in backticks" >&2
    bad=1
  done
done < <(git rev-list --no-merges "$base..$head")

if [ -n "${PR_BODY:-}" ]; then
  for r in $(foreign_closes <<<"$PR_BODY"); do
    echo "PR body: closing keyword before $r would close it on merge; write 'waits on $r' or put it in backticks" >&2
    bad=1
  done
fi

exit "$bad"
