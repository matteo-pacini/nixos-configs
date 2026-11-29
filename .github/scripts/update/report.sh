#!/usr/bin/env bash
# Print the report section of the update PRs as markdown: the state of every
# WAIT-FOR / WATCH tag, and hand-pinned versions next to upstream's newest.
# Changes no file. A lookup that fails prints "unknown" or "not checked".
# Uses `gh` (GH_TOKEN) for GitHub PR, issue and release state.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1
source .github/scripts/update/lib.sh

# Locked nixpkgs input $1's version of attr $2.
pkg_version() {
  nix eval --raw --inputs-from . "$1#$2.version" 2>/dev/null || echo unknown
}

# GitHub "owner/repo kind number" from a URL or owner/repo#N.
gh_ref() {
  sed -nE \
    -e 's#^https://github\.com/([^/]+/[^/]+)/(pull|issues|discussions)/([0-9]+).*#\1 \2 \3#p' \
    -e 's#^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)\#([0-9]+)$#\1 issues \2#p' \
    <<<"$1"
}

# Prints "met|open|unknown detail".
check() {
  local cond=$1 ref=$2 repo kind num state attr want v
  case $cond in
    version)
      # ref: "<attr> >= <ver>: <url>"
      read -r attr _ want <<<"${ref%%:*}"
      local line=""
      local all=met
      for input in nixpkgs nixpkgs-master; do
        v=$(pkg_version "$input" "$attr")
        if [ "$v" = unknown ]; then
          all=unknown
        elif version_lt "$v" "$want"; then
          [ "$all" = met ] && all=open
        fi
        line+="$input $v, "
      done
      if [ "$all" = met ]; then
        echo "met ${line}need $want: can be dropped"
      else
        echo "$all ${line}need $want"
      fi
      ;;
    merged | closed)
      read -r repo kind num <<<"$(gh_ref "$ref")"
      if [ -n "${num:-}" ]; then
        case $kind in
          pull)
            state=$(gh api "repos/$repo/pulls/$num" --jq 'if .merged then "merged" else .state end' 2>/dev/null)
            ;;
          issues)
            state=$(gh api "repos/$repo/issues/$num" --jq .state 2>/dev/null)
            ;;
          discussions)
            # shellcheck disable=SC2016 # GraphQL variables, not shell
            state=$(gh api graphql -F owner="${repo%/*}" -F name="${repo#*/}" -F num="$num" \
              -f query='query($owner:String!,$name:String!,$num:Int!){repository(owner:$owner,name:$name){discussion(number:$num){closed}}}' \
              --jq 'if .data.repository.discussion.closed then "closed" else "open" end' 2>/dev/null)
            ;;
        esac
      elif [[ $ref =~ ^https://gitlab\.[^/]+/ ]] && [[ $ref =~ ^(https://[^/]+)/(.+)/-/merge_requests/([0-9]+) ]]; then
        local project=${BASH_REMATCH[2]//\//%2F}
        state=$(curl -fsS "${BASH_REMATCH[1]}/api/v4/projects/$project/merge_requests/${BASH_REMATCH[3]}" \
          | jq -r .state 2>/dev/null)
      fi
      if [ -z "${state:-}" ]; then
        echo "unknown not checked"
      elif { [ "$cond" = merged ] && [ "$state" = merged ]; } \
        || { [ "$cond" = closed ] && { [ "$state" = closed ] || [ "$state" = merged ]; }; }; then
        echo "met $state"
      else
        echo "open $state"
      fi
      ;;
    *)
      echo "manual check by hand"
      ;;
  esac
}

met=()
rest=()
while IFS= read -r hit; do
  loc=${hit%%:*}
  hit=${hit#*:}
  loc+=":${hit%%:*}"
  text=${hit#*:}
  if [[ $text =~ WAIT-FOR\ (unstable|merged|closed|green|version|manual):\ (.*)$ ]]; then
    cond=${BASH_REMATCH[1]}
    ref=${BASH_REMATCH[2]}
  elif [[ $text =~ WATCH:\ (https?://[^ ]+) ]]; then
    cond=WATCH
    ref=${BASH_REMATCH[1]}
  else
    continue
  fi
  read -r result detail <<<"$(check "$cond" "$ref")"
  # The condition word follows the ref: "closed" before a ref is a closing keyword.
  line="- \`$loc\` (\`$ref\`): $cond -> **$result**, $detail"
  if [ "$result" = met ]; then met+=("$line"); else rest+=("$line"); fi
done < <(git grep -nE 'WAIT-FOR|WATCH:' -- ':!*.md')

echo "## Report"
echo
echo "### WAIT-FOR tags"
echo
printf '%s\n' "${met[@]}" "${rest[@]}" | grep -v '^$'
echo
echo "### Hand pins (report only)"
echo

# comin
cur=$(sed -nE 's#^ *comin\.url = "github:nlewo/comin/([^"]+)";$#\1#p' flake.nix)
latest=$(newest_tag https://github.com/nlewo/comin 2>/dev/null)
echo "- comin (\`flake.nix\`): ${cur:-unknown}, newest tag ${latest:-unknown}"

# n8n: its release tags are "n8n@X.Y.Z".
cur=$(sed -nE 's#^ *image = "docker\.n8n\.io/n8nio/n8n:([^"]+)";$#\1#p' hosts/Nexus/services/n8n/docker-compose.nix)
latest=$(gh api repos/n8n-io/n8n/releases/latest --jq .tag_name 2>/dev/null)
latest=${latest#n8n@}
echo "- n8n image (\`hosts/Nexus/services/n8n/docker-compose.nix\`): ${cur:-unknown}, newest release ${latest:-unknown}"

# kokoro-wyoming: Docker Hub tags, plain X.Y.Z only (others are cuda-* and v-prefixed twins).
cur=$(sed -nE 's#^ *image = "docker\.io/nordwestt/kokoro-wyoming:([^"]+)";$#\1#p' hosts/Nexus/services/home-assistant/default.nix)
latest=$(curl -fsS 'https://hub.docker.com/v2/repositories/nordwestt/kokoro-wyoming/tags?page_size=100' 2>/dev/null \
  | jq -r '.results[].name' 2>/dev/null | grep -E '^[0-9]+(\.[0-9]+)*$' | sort -V | tail -n1)
echo "- kokoro-wyoming image (\`hosts/Nexus/services/home-assistant/default.nix\`): ${cur:-unknown}, newest tag ${latest:-unknown}"

# Kernel series pin.
attr=$(sed -nE 's#^ *boot\.kernelPackages = pkgs\.(linuxPackages_[0-9_]+);$#\1#p' modules/nixos/kernel.nix)
if [ -n "$attr" ]; then
  v=$(nix eval --raw --inputs-from . "nixpkgs#$attr.kernel.version" 2>/dev/null) || v="missing from the locked nixpkgs"
else
  attr=unknown v=unknown
fi
latest=$(nix eval --raw --inputs-from . nixpkgs#linuxPackages_latest.kernel.version 2>/dev/null || echo unknown)
echo "- kernel (\`modules/nixos/kernel.nix\`): $attr is ${v:-unknown}; linuxPackages_latest is $latest"

# mpv vendored files: README provenance table, one pinned ref per SoM branch.
readme=modules/home-manager/mpv/README.md
som=https://github.com/JySzE/SoM-MPV-Config
pins=$(awk -F'|' '/^\| `/ && $3 ~ /SoM/ {
    branch = ($3 ~ /^ *SoM branch `/) ? $3 : "main"
    sub(/^ *SoM branch `/, "", branch); sub(/`.*/, "", branch)
    if (match($4, /`[0-9a-f]+`/)) print branch, substr($4, RSTART + 1, RLENGTH - 2)
  }' "$readme" | sort -u)
if [ -z "$pins" ]; then
  echo "- mpv vendored files (\`$readme\`): unknown"
fi
while read -r branch ref; do
  [ -n "$branch" ] || continue
  head=$(git ls-remote "$som" "refs/heads/$branch" 2>/dev/null | cut -c1-10)
  if [ -z "$head" ]; then
    state=unknown
  elif [[ $head == "$ref"* ]]; then
    state="up to date"
  else
    state="upstream at \`$head\`"
  fi
  echo "- mpv vendored files from SoM \`$branch\` (\`$readme\`): pinned \`$ref\`, $state"
done <<<"$pins"
