#!/usr/bin/env bash
# Post or remove the "package updates held" comment on the open lock PR.
# Usage: hold-note.sh post|clear. Needs GH_TOKEN and GITHUB_REPOSITORY; the
# comment is found again by its marker, so there is at most one.
set -euo pipefail

marker='<!-- package-updates-hold -->'
pr=$(gh pr list --repo "$GITHUB_REPOSITORY" --head automated/flake-update --base master \
  --state open --json number --jq '.[0].number // empty')
[ -n "$pr" ] || exit 0

id=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$pr/comments" \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$marker\"))) | .id" \
  | head -n1)

case $1 in
  post)
    body="$marker
Package updates are held: pr-build failed on this PR's head, so the package PR is not pushed this week. A successful re-run of pr-build here, or a fixed push, starts it."
    if [ -n "$id" ]; then
      gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -f body="$body" >/dev/null
    else
      gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$pr/comments" -f body="$body" >/dev/null
    fi
    ;;
  clear)
    [ -z "$id" ] || gh api --method DELETE "repos/$GITHUB_REPOSITORY/issues/comments/$id" >/dev/null
    ;;
  *)
    echo "usage: hold-note.sh post|clear" >&2
    exit 1
    ;;
esac
