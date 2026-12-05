#!/usr/bin/env bash
# Usage: wait-for.sh SRC. Fails on a WAIT-FOR or WATCH tag that
# .github/scripts/update/report.sh cannot read (it skips those silently), and on
# a tag in a patch file (editing a patch rebuilds its package: tag the code that
# applies it). Markdown is not scanned: docs may quote the grammar.
set -euo pipefail
cd "$1"

ghnum='[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+'
url='https?://[^ ]+'
gh='https://github\.com/[^/ ]+/[^/ ]+'
declare -A grammar=(
  [unstable]="^($ghnum|$url)"
  [merged]="^($ghnum|$gh/pull/[0-9]+|https://gitlab\.[^/ ]+/[^ ]+/-/merge_requests/[0-9]+)"
  [closed]="^($ghnum|$gh/(issues|pull|discussions)/[0-9]+)"
  [green]="^$url"
  [version]="^[A-Za-z0-9_.+-]+ >= [0-9][^ :]*: $url"
  [manual]="^($url|none) \(checked [0-9]{4}-[0-9]{2}-[0-9]{2}\)"
)

bad=0
while IFS= read -r hit; do
  loc=${hit%%:*}
  rest=${hit#*:}
  loc+=":${rest%%:*}"
  text=${rest#*:}
  loc=${loc#./}
  case $loc in
    *.patch:* | *.diff:*)
      echo "$loc: tag in a patch file; tag the code that applies the patch" >&2
      bad=1
      continue
      ;;
  esac
  if [[ $text == *WAIT-FOR* ]]; then
    tag=${text#*WAIT-FOR}
    if [[ $tag =~ ^\ (unstable|merged|closed|green|version|manual):\ (.*)$ ]] \
      && [[ ${BASH_REMATCH[2]} =~ ${grammar[${BASH_REMATCH[1]}]} ]]; then
      continue
    fi
    echo "$loc: malformed tag: WAIT-FOR${tag}" >&2
  else
    tag=${text#*WATCH:}
    [[ $tag =~ ^\ $url ]] && continue
    echo "$loc: malformed tag: WATCH:${tag}" >&2
  fi
  bad=1
done < <(grep -rnIE 'WAIT-FOR|WATCH:' --exclude='*.md' \
  --exclude=wait-for.sh --exclude=report.sh . || true)

if [ "$bad" != 0 ]; then
  cat >&2 <<'EOF'
Grammar, one tag per line:
  WAIT-FOR unstable: <owner/repo#N or URL>
  WAIT-FOR merged: <owner/repo#N, GitHub PR URL or GitLab MR URL>
  WAIT-FOR closed: <owner/repo#N, GitHub issue, PR or discussion URL>
  WAIT-FOR green: <Hydra job URL>
  WAIT-FOR version: <attr> >= <version>: <URL>
  WAIT-FOR manual: <URL or none> (checked YYYY-MM-DD)
  WATCH: <URL>
EOF
  exit 1
fi
