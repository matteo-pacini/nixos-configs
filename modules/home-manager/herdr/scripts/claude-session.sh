# Claude Code SessionStart/SessionEnd hook: keeps the claude.session label on
# this herdr-core terminal in step with the running session, for
# herdr-claude-resume.
#
#   claude-session start|end   (hook JSON on stdin)
#
# Only a deliberate quit clears the label, so one left behind marks a session
# to resume. The same quit turns the keep-cache-warm switch off (lib/warm.js),
# here and on every live Claude Code sub-agent under this terminal: a session
# started here later must not inherit it, and sub-agents of a session that
# ended have nobody left to report to.
#
# A sub-agent's first session copies the switch from the terminal that started
# it, so one started under a kept-warm agent is kept warm too. Only its first:
# a later Claude Code in the same terminal (`claude -p` from a tool call) finds
# claude.session already set and leaves a switch turned off by hand alone. Only
# a parent on this machine: a remote one is a round trip that could hold the
# session's start. No-op outside herdr-core; never fails the hook.

[ -n "${HC_TERMINAL_ID:-}" ] || exit 0
input=$(cat)

case "${1:-}" in
  start)
    session=$(jq -r '.session_id // empty' <<<"$input" || true)
    if [ "$(jq -r '.source // empty' <<<"$input" || true)" = startup ]; then
      parent=$(hc get "$HC_TERMINAL_ID" --json | jq -r 'select((.labels["claude.session"] // "") == "") | .parent // empty' || true)
      case "$parent" in
        "" | */*) ;;
        *)
          if [ -n "$(hc get "$parent" --json | jq -r '.labels["agent.keep_warm"] // empty' || true)" ]; then
            hc label "$HC_TERMINAL_ID" agent.keep_warm=1
          fi
          ;;
      esac
    fi
    [ -n "$session" ] && hc label "$HC_TERMINAL_ID" "claude.session=$session"
    ;;
  end)
    case "$(jq -r '.reason // empty' <<<"$input")" in
      # /exit, Ctrl+C twice, /logout.
      prompt_input_exit | logout)
        hc label "$HC_TERMINAL_ID" claude.session= agent.keep_warm= agent.warm_state= agent.warm_failed=
        hc ls --json | jq -r --arg me "$HC_TERMINAL_ID" '
          [.terminals[]] as $all
          | def under($a): [$all[] | select(.parent == $a and .state == "live")] as $k | $k[], ($k[] | under(.address));
          under($me) | select(.agent == "claude-code") | .address' |
          while read -r sub; do
            hc label "$sub" agent.keep_warm= agent.warm_state= agent.warm_failed=
          done
        ;;
      # "other" is a signal (the core stopping at shutdown, a kill): resume
      # it, switch and all. "clear" starts the next session ~40 ms later from
      # a separate hook process, so clearing could land after the new label,
      # and the work in the pane carries on.
      *) ;;
    esac
    ;;
esac >/dev/null 2>&1 || true
