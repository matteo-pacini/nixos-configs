# Claude Code statusLine command for every herdr-core host.
# Renders the in-pane status line with ccstatusline and, inside a herdr-core
# terminal, sets context usage, prompt-cache expiry and lifetime, model, effort,
# version and the session's name as terminal labels for the mods to draw:
# claude.name for a name a person gave, claude.auto_title for the title Claude
# Code made up for a session nobody named; at most one of them is set. They
# count the cache down themselves.
# Also where the agent works (agent.dir, and agent.worktree and
# agent.worktree_branch inside a worktree; lib/place.js), labelled only when
# that changes, as the status line runs after every message.
input=$(cat)

if [ -n "${HC_TERMINAL_ID:-}" ]; then
  # Unit separator, not tab: read collapses runs of IFS whitespace, which
  # would shift fields whenever one of them is empty.
  # Expiry comes from Claude Code, not the transcript: requests that write no
  # transcript entry (the away summary) refresh the cache too. A null expiry
  # with caching observed means the last response missed the cache: 0, cold.
  IFS=$'\037' read -r pct ktokens cache_seen session cache_until cache_ttl model effort version name transcript dir worktree worktree_branch <<EOF
$(printf '%s' "$input" | jq -r '
  [ (.context_window.used_percentage // "" | tostring)
  , ((.context_window.total_input_tokens // 0) / 1000 | floor | tostring)
  , (.prompt_cache | if . == null or .caching_observed == false then "" else "1" end)
  , (.session_id // "")
  , (.prompt_cache
      | if . == null or .caching_observed == false then ""
        else (.expires_at // 0 | floor | tostring) end)
  , (.prompt_cache | if . == null or .caching_observed == false then "" else .ttl // "" end)
  , (.model.display_name // "")
  , (.effort.level // "")
  , (.version // "")
  , (.session_name // "")
  , (.transcript_path // "")
  , (.workspace.current_dir // "")
  , (.worktree.path // "")
  , (.worktree.branch // "")
  ] | join("\u001f")')
EOF

  cache=("agent.cache_until=$cache_until" "agent.cache_ttl=$cache_ttl" "agent.cache_session=${cache_seen:+$session}")
  # A session that was quit and resumed reports no cache until its first
  # request, but the one it had still stands: its labels stay, or the pane
  # would show no expiry and the herdr-keep-warm mod would let it run out.
  if [ -z "$cache_seen" ] && [ -n "$session" ] &&
    [ "$(hc get "$HC_TERMINAL_ID" --json 2>/dev/null | jq -r '.labels["agent.cache_session"] // ""' 2>/dev/null)" = "$session" ]; then
    cache=()
  fi

  # The place last labelled, so an unchanged one isn't sent again.
  state="${XDG_RUNTIME_DIR:-/tmp}/herdr-statusline/$HC_TERMINAL_ID"

  # session_name is also the title Claude Code makes up for a session nobody
  # named. A given name (/rename, or claude-title.sh's sessionTitle) is the
  # transcript's last custom-title; a made-up one never is. The answer is kept
  # in "$state.name" for this session and name, so the transcript is read
  # only when either changes. grep -a: one NUL byte in the transcript would
  # make grep take it for binary and print no line.
  given=""
  if [ -n "$name" ]; then
    key="$session"$'\037'"$name"
    known=$(cat "$state.name" 2>/dev/null || true)
    if [ "${known%$'\037'*}" = "$key" ]; then
      given=${known##*$'\037'}
    else
      last=$(grep -aF '"type":"custom-title"' "$transcript" 2>/dev/null | tail -n 1 | jq -r '.customTitle // ""' 2>/dev/null || true)
      if [ "$last" = "$name" ]; then given=1; fi
      { mkdir -p "${state%/*}" && printf '%s' "$key"$'\037'"$given" >"$state.name"; } 2>/dev/null || true
    fi
  fi
  auto=$name
  if [ -n "$given" ]; then auto=""; else name=""; fi

  here="$dir"$'\037'"$worktree"$'\037'"$worktree_branch"
  place=()
  if [ "$(cat "$state" 2>/dev/null)" != "$here" ]; then
    place=("agent.dir=$dir" "agent.worktree=$worktree" "agent.worktree_branch=$worktree_branch")
  fi

  # An empty value removes the label.
  if hc label "$HC_TERMINAL_ID" "agent.ctx=${pct%%.*}" "agent.ctxk=${pct:+$ktokens}" \
    "${cache[@]}" "agent.model=$model" \
    "agent.effort=$effort" "agent.version=$version" "claude.name=$name" "claude.auto_title=$auto" "${place[@]}" \
    >/dev/null 2>&1 && [ "${#place[@]}" -gt 0 ]; then
    { mkdir -p "${state%/*}" && printf '%s' "$here" >"$state"; } 2>/dev/null || true
  fi
fi

printf '%s' "$input" | npx -y ccstatusline@latest
