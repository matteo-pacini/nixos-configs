#!/usr/bin/env bash
# Tests for the hook scripts in ../../scripts, run with errexit, nounset and
# pipefail as writeShellApplication runs them. `hc` is a fake on PATH that
# appends its arguments, one per line, to $HC_LOG.
# Usage: run.sh <scripts dir>   (needs bash, jq, coreutils, grep, sed, awk on PATH)
set -euo pipefail

scripts=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/bin"
# The bash running this, not /usr/bin/env: the Nix build sandbox has no env.
cat >"$work/bin/hc" <<EOF
#!$BASH
printf '%s\n' "\$@" >>"\$HC_LOG"
EOF
chmod +x "$work/bin/hc"
# claude-statusline.sh keeps state under $XDG_RUNTIME_DIR: a fresh one per run,
# so no run sees another's state or touches the real one.
mkdir "$work/run"
export PATH="$work/bin:$PATH" HC_LOG="$work/hc.log" XDG_RUNTIME_DIR="$work/run"

failed=0
check() { # name expected actual
  if [ "$2" == "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/     /'
    failed=1
  fi
}
run() { # script, stdin from the caller
  : >"$HC_LOG"
  bash -euo pipefail "$scripts/$1" >"$work/stdout"
  check "$1 prints nothing" "" "$(cat "$work/stdout")"
}

# ---- codex-labels.sh ----
# Rollout lines as Codex 0.166 writes them, cut to the fields the script reads.
cat >"$work/rollout.jsonl" <<'EOF'
{"timestamp":"2026-11-06T10:37:39.669Z","type":"session_meta","payload":{"cli_version":"0.166.0"}}
{"type":"turn_context","payload":{"effort":"medium","model":"gpt-6-astra"}}
{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":20000}}}}
{"type":"turn_context","payload":{"effort":"high","model":"gpt-6-astra"}}
{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":78220}}}}
EOF
hook() { jq -nc --arg t "$1" '{session_id: "s-1", transcript_path: $t, model: "gpt-6-astra", hook_event_name: "Stop"}'; }

HC_TERMINAL_ID=t7 run codex-labels.sh <<<"$(hook "$work/rollout.jsonl")"
# The version comes from the rollout here: this test's parent isn't Codex.
# Context: (78220 - 12000) * 100 / (258400 - 12000) = 26.9 -> 27; the last
# turn's effort and token count win.
check "codex-labels: labels from the last turn" "$(printf '%s\n' label t7 codex.session=s-1 agent.model=gpt-6-astra \
  agent.effort=high agent.version=0.166.0 agent.ctx=27 agent.ctxk=78)" "$(cat "$HC_LOG")"

HC_TERMINAL_ID=t7 run codex-labels.sh <<<"$(hook "$work/missing.jsonl")"
check "codex-labels: no transcript clears what it can't read" "$(printf '%s\n' label t7 codex.session=s-1 agent.model=gpt-6-astra \
  agent.effort= agent.version= agent.ctx= agent.ctxk=)" "$(cat "$HC_LOG")"

(unset HC_TERMINAL_ID; run codex-labels.sh <<<"$(hook "$work/rollout.jsonl")")
check "codex-labels: outside herdr, labels nothing" "" "$(cat "$HC_LOG")"

ask() { # event tool tool_input-json
  : >"$HC_LOG"
  jq -nc --arg e "$1" --arg t "$2" --argjson i "$3" '{hook_event_name: $e, tool_name: $t, tool_input: $i}' |
    HC_TERMINAL_ID=t2 bash -euo pipefail "$scripts/agent-ask.sh"
  sed -n '3,4p' "$HC_LOG"
}
check "agent-ask: a command and its description" "$(printf '%s\n' 'agent.ask=Bash: rm -rf build' 'agent.ask_detail=Clean the build')" \
  "$(ask PermissionRequest Bash '{"command":"rm -rf build\nmore","description":"Clean the build"}')"
check "agent-ask: a question" "$(printf '%s\n' 'agent.ask=Which one?' 'agent.ask_detail=')" \
  "$(ask PermissionRequest AskUserQuestion '{"questions":[{"question":"Which one?"}]}')"
check "agent-ask: a Codex patch names its first file" "$(printf '%s\n' 'agent.ask=Edit src/a.rs' 'agent.ask_detail=')" \
  "$(ask PermissionRequest apply_patch '{"command":"*** Begin Patch\n*** Update File: src/a.rs\n*** Add File: b"}')"
check "agent-ask: a file" "$(printf '%s\n' 'agent.ask=Write: /tmp/x' 'agent.ask_detail=')" \
  "$(ask PermissionRequest Write '{"file_path":"/tmp/x"}')"
check "agent-ask: any other event clears both" "$(printf '%s\n' 'agent.ask=' 'agent.ask_detail=')" \
  "$(ask PostToolUse Bash '{"command":"ls"}')"
# Interrupt input after Esc at a permission prompt, as Claude Code 2.1.337's
# hook types spell it: no tool.
check "agent-ask: a denied prompt's interrupt clears both" "$(printf '%s\n' 'agent.ask=' 'agent.ask_detail=')" \
  "$(: >"$HC_LOG"; echo '{"session_id":"s1","hook_event_name":"Interrupt","source":"user","reason":"permission_denied","via":"terminal"}' |
    HC_TERMINAL_ID=t2 bash -euo pipefail "$scripts/agent-ask.sh"; sed -n '3,4p' "$HC_LOG")"

# ---- codex-hooks.jq ----
# The commands as agent-labels.nix passes them, in an invented profile.
L=/etc/profiles/per-user/ada/bin/herdr-codex-labels A=/etc/profiles/per-user/ada/bin/herdr-agent-ask
merge() { jq -f "$scripts/codex-hooks.jq" --arg labels "${1:-$L}" --arg ask "${2:-$A}"; }
stop() { jq -c '[.hooks.Stop[].hooks[].command]'; }
mine='{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}'
once=$(merge <<<"$mine")
twice=$(merge <<<"$once")
check "codex-hooks: idempotent" "$once" "$twice"
check "codex-hooks: keeps other hooks, adds ours once, last" "[\"mine\",\"$L\",\"$A\"]" "$(stop <<<"$twice")"
check "codex-hooks: a changed definition replaces the old one" "[{\"command\":\"$A\",\"timeout\":3}]" \
  "$(merge <<<'{"hooks":{"Interrupt":[{"hooks":[{"type":"command","command":"herdr-agent-ask","timeout":99}]}]}}' |
    jq -c '[.hooks.Interrupt[].hooks[] | {command, timeout}]')"
check "codex-hooks: from an empty file" "9" "$(merge <<<'{}' | jq '[.hooks[][]] | length')"
bare=$(merge herdr-codex-labels herdr-agent-ask <<<"$mine")
check "codex-hooks: bare names, as written before, are in every event" "9" \
  "$(jq '[.hooks[][].hooks[].command | select(. == "herdr-codex-labels" or . == "herdr-agent-ask")] | length' <<<"$bare")"
check "codex-hooks: bare names give way to the absolute commands, once each, last" "$once" "$(merge <<<"$bare")"
check "codex-hooks: another directory's copy of ours is replaced" "[\"$L\",\"$A\"]" \
  "$(merge <<<'{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/herdr-codex-labels"}]},{"hooks":[{"type":"command","command":"/old/bin/herdr-agent-ask","timeout":3}]}]}}' | stop)"
logger='{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"my-herdr-agent-ask-logger"},{"type":"command","command":"/opt/bin/herdr-codex-labels-audit"}]}]}}'
check "codex-hooks: a foreign command containing our name is kept" \
  "[\"my-herdr-agent-ask-logger\",\"/opt/bin/herdr-codex-labels-audit\",\"$L\",\"$A\"]" "$(merge <<<"$logger" | stop)"
check "codex-hooks: idempotent with foreign commands containing our name" "$(merge <<<"$logger")" \
  "$(merge <<<"$logger" | merge | merge)"

# ---- claude-statusline.sh ----
# Status-line input with `prompt_cache` = $1, as Claude Code 2.1.322 sends it,
# cut to the fields the script reads. `hc get` answers with a terminal whose
# agent.cache_session label is $CACHE_OF; `hc label` fails when $LABEL_FAILS
# is set. The renderer, npx, is a fake that prefixes its input.
mkdir "$work/slbin"
cat >"$work/slbin/npx" <<EOF
#!$BASH
printf 'rendered:'
cat
EOF
chmod +x "$work/slbin/npx"
cat >"$work/slbin/hc" <<EOF
#!$BASH
if [ "\$1" = get ]; then printf '{"labels":{"agent.cache_session":"%s"}}\n' "\${CACHE_OF:-}"; exit; fi
printf '%s\n' "\$@" >>"\$HC_LOG"
[ -z "\${LABEL_FAILS:-}" ]
EOF
chmod +x "$work/slbin/hc"
cache() {
  : >"$HC_LOG"
  jq -nc --argjson c "$1" '{session_id: "s1", model: {display_name: "Fable 5.2"}, effort: {level: "high"}, version: "2.1.322",
    context_window: {used_percentage: 14.2, total_input_tokens: 139500}, prompt_cache: $c}' |
    HC_TERMINAL_ID=t4 PATH="$work/slbin:$PATH" bash -euo pipefail "$scripts/claude-statusline.sh" >/dev/null
  grep -E '^agent\.cache' "$HC_LOG" | paste -sd ' '
}
check "claude-statusline: the cache's expiry and lifetime" "agent.cache_until=1795041084 agent.cache_ttl=1h agent.cache_session=s1" \
  "$(cache '{"warm":true,"caching_observed":true,"ttl":"1h","expires_at":1795041084.6}')"
check "claude-statusline: a 5-minute cache" "agent.cache_until=1795038309 agent.cache_ttl=5m agent.cache_session=s1" \
  "$(cache '{"warm":true,"caching_observed":true,"ttl":"5m","expires_at":1795038309}')"
check "claude-statusline: a missed cache is cold, its lifetime kept" "agent.cache_until=0 agent.cache_ttl=1h agent.cache_session=s1" \
  "$(cache '{"warm":false,"caching_observed":true,"ttl":"1h","expires_at":null}')"
check "claude-statusline: no caching seen yet clears them" "agent.cache_until= agent.cache_ttl= agent.cache_session=" \
  "$(cache '{"warm":false,"caching_observed":false,"ttl":"1h","expires_at":null}')"
check "claude-statusline: after another session's cache too" "agent.cache_until= agent.cache_ttl= agent.cache_session=" \
  "$(CACHE_OF=s0 cache '{"warm":false,"caching_observed":false,"ttl":"1h","expires_at":null}')"
check "claude-statusline: a resumed session keeps the cache it had" "" \
  "$(CACHE_OF=s1 cache '{"warm":false,"caching_observed":false,"ttl":"1h","expires_at":null}')"
check "claude-statusline: and still sets its other labels" \
  "label t4 agent.ctx=14 agent.ctxk=139 agent.model=Fable 5.2 agent.effort=high agent.version=2.1.322 claude.name= claude.auto_title=" "$(paste -sd ' ' "$HC_LOG")"
check "claude-statusline: all its labels, in one call" \
  "label t4 agent.ctx=14 agent.ctxk=139 agent.cache_until=0 agent.cache_ttl= agent.cache_session=s1 agent.model=Fable 5.2 agent.effort=high agent.version=2.1.322 claude.name= claude.auto_title=" \
  "$(cache '{"caching_observed":true}' >/dev/null; paste -sd ' ' "$HC_LOG")"
# `session_name` = $1 on session $SESSION (s1) of terminal t4, with the
# transcript at $2; prints the name labels sent. Transcript lines are as
# Claude Code 2.1.332 writes them, cut to the fields the script reads.
named() {
  : >"$HC_LOG"
  jq -nc --arg n "$1" --arg t "$2" --arg s "${SESSION:-s1}" '{session_id: $s, session_name: $n, transcript_path: $t}' |
    HC_TERMINAL_ID=t4 PATH="$work/slbin:$PATH" bash -euo pipefail "$scripts/claude-statusline.sh" >/dev/null
  grep -E '^claude\.(name|auto_title)' "$HC_LOG" | paste -sd ' '
}
tr="$work/transcript.jsonl"
cat >"$tr" <<'EOF'
{"type":"custom-title","customTitle":"old name","sessionId":"s1"}
{"type":"user","message":{"role":"user","content":"hi"}}
{"type":"custom-title","customTitle":"new sunshine","sessionId":"s1"}
{"type":"ai-title","aiTitle":"Single word reply","sessionId":"s1"}
EOF
check "claude-statusline: a given name, spaces and all" "claude.name=new sunshine claude.auto_title=" "$(named "new sunshine" "$tr")"
check "claude-statusline: a made-up title is not the name" "claude.name= claude.auto_title=Single word reply" \
  "$(SESSION=s2 named "Single word reply" "$tr")"
check "claude-statusline: nor is a name given earlier" "claude.name= claude.auto_title=old name" "$(SESSION=s3 named "old name" "$tr")"
check "claude-statusline: no transcript, no given name" "claude.name= claude.auto_title=new sunshine" \
  "$(SESSION=s4 named "new sunshine" "$work/none.jsonl")"
echo '{"type":"ai-title","aiTitle":"Single word reply","sessionId":"s5"}' >"$work/unnamed.jsonl"
check "claude-statusline: an unnamed session's transcript" "claude.name= claude.auto_title=Single word reply" \
  "$(SESSION=s5 named "Single word reply" "$work/unnamed.jsonl")"
check "claude-statusline: no name, neither label" "claude.name= claude.auto_title=" "$(named "" "$tr")"
# One NUL byte anywhere makes grep take the whole transcript for binary.
printf '{"type":"user","message":{"role":"user","content":"a\0b"}}\n{"type":"custom-title","customTitle":"nul safe","sessionId":"s6"}\n' >"$work/nul.jsonl"
check "claude-statusline: a given name in a transcript with a NUL byte" "claude.name=nul safe claude.auto_title=" \
  "$(SESSION=s6 named "nul safe" "$work/nul.jsonl")"
# The answer is kept for the session and name: the transcript isn't read again.
check "claude-statusline: the same name again, transcript gone" "claude.name=new sunshine claude.auto_title=" \
  "$(named "new sunshine" "$tr" >/dev/null; named "new sunshine" "$work/none.jsonl")"

# Where the agent works: `workspace` and, inside a worktree, `worktree` = $2,
# as Claude Code sends them, on terminal $T (t5); prints the place labels sent.
place() {
  : >"$HC_LOG"
  jq -nc --arg d "$1" --argjson w "${2:-null}" '{session_id: "s1", workspace: {current_dir: $d, project_dir: "/r/nixos-configs"}}
    + (if $w then {worktree: $w} else {} end)' |
    HC_TERMINAL_ID="${T:-t5}" PATH="$work/slbin:$PATH" bash -euo pipefail "$scripts/claude-statusline.sh" >/dev/null
  grep -E '^agent\.(dir|worktree)' "$HC_LOG" | paste -sd ' '
}
peek='{"name":"peek","path":"/r/nixos-configs/.claude/worktrees/peek","branch":"feat/peek","original_cwd":"/r/nixos-configs"}'
check "claude-statusline: the first run labels where it works" "agent.dir=/r/nixos-configs agent.worktree= agent.worktree_branch=" \
  "$(place /r/nixos-configs)"
check "claude-statusline: the same place again isn't sent" "" "$(place /r/nixos-configs)"
check "claude-statusline: nor are the other labels held back" "label t5 agent.ctx= agent.ctxk=" "$(sed -n '1,4p' "$HC_LOG" | paste -sd ' ')"
check "claude-statusline: a cd labels it again" "agent.dir=/r/herdr agent.worktree= agent.worktree_branch=" "$(place /r/herdr)"
check "claude-statusline: a worktree's path and branch" \
  "agent.dir=/r/nixos-configs/.claude/worktrees/peek agent.worktree=/r/nixos-configs/.claude/worktrees/peek agent.worktree_branch=feat/peek" \
  "$(place /r/nixos-configs/.claude/worktrees/peek "$peek")"
check "claude-statusline: leaving it clears them" "agent.dir=/r/nixos-configs agent.worktree= agent.worktree_branch=" \
  "$(place /r/nixos-configs)"
check "claude-statusline: each terminal keeps its own" "agent.dir=/r/nixos-configs agent.worktree= agent.worktree_branch=" \
  "$(T=t6 place /r/nixos-configs)"
check "claude-statusline: a failed label is sent again" "agent.dir=/r/a agent.worktree= agent.worktree_branch=" \
  "$(LABEL_FAILS=1 place /r/a >/dev/null; place /r/a)"
check "claude-statusline: outside herdr, labels nothing" "" \
  "$(: >"$HC_LOG"; echo '{"session_id":"s1","workspace":{"current_dir":"/r/b"}}' |
    (unset HC_TERMINAL_ID; PATH="$work/slbin:$PATH" bash -euo pipefail "$scripts/claude-statusline.sh" >/dev/null); cat "$HC_LOG")"

# ---- claude-title.sh ----
# `hc get` answers with terminal t7 as `hc get --json` gives it, cut to what
# the script reads, with $TITLE_LABELS as its labels; `hc label` is logged on
# one line. The hook's input is as Claude Code 2.1.322 sends it, cut to the
# fields a hook can count on: `session_title` only for a session with a custom
# name, `source` only on SessionStart.
mkdir "$work/titlebin"
cat >"$work/titlebin/hc" <<FAKE
#!$BASH
case \$1 in
  get)
    [ -z "\${HC_GET_FAILS:-}" ] || exit 1
    printf '{"address":"t7","name":null,"title":"x","state":"live","labels":%s}\n' "\$TITLE_LABELS"
    ;;
  *)
    echo "\$*" >>"\$HC_LOG"
    [ -z "\${HC_LABEL_FAILS:-}" ] || exit 1
    ;;
esac
FAKE
chmod +x "$work/titlebin/hc"
printf hi >"$work/prompt"
# Runs the hook for event $2 (session named $3, SessionStart source $4) on a
# terminal with labels $1, the prompt being $PROMPT_FILE's text; prints what
# it printed, then what it labelled.
title() {
  : >"$HC_LOG"
  jq -nc --arg e "$2" --arg t "${3:-}" --arg s "${4:-}" --rawfile p "${PROMPT_FILE:-$work/prompt}" \
    '{session_id: "s-1", transcript_path: "/x/s-1.jsonl", cwd: "/x", hook_event_name: $e}
      + (if $e == "UserPromptSubmit" then {prompt: $p, permission_mode: "default"} else {} end)
      + (if $t == "" then {} else {session_title: $t} end)
      + (if $s == "" then {} else {source: $s} end)' |
    TITLE_LABELS=$1 HC_TERMINAL_ID=t7 PATH="$work/titlebin:$PATH" bash -euo pipefail "$scripts/claude-title.sh"
  echo "exit $?"
  cat "$HC_LOG"
}
gives() { printf '{"hookSpecificOutput":{"hookEventName":"%s","sessionTitle":"%s"}}\nexit 0\n' "${2:-UserPromptSubmit}" "$1"; }
taken='label t7 agent.name= agent.name_base= agent.name_session='
named() { jq -nc --arg n "$1" --arg b "${2:-}" --arg s "${3-absent}" \
  '{"agent.name": $n, "agent.model": "Fable 5.2"} + (if $b == "" then {} else {"agent.name_base": $b} end)
    + (if $s == "absent" then {} else {"claude.title": ($s | tojson)} end)'; }

check "claude-title: a rename reaches a session never named" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(named herdr-cleanup 'Fix pane header labels' '')" UserPromptSubmit)"
check "claude-title: a rename replaces a name Claude Code still has" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(named herdr-cleanup old old)" UserPromptSubmit old)"
check "claude-title: a /rename after the workbench rename wins" \
  "$(printf '%s\n' 'exit 0' "$taken claude.title=\"from-claude\"")" \
  "$(title "$(named herdr-cleanup old old)" UserPromptSubmit from-claude)"
check "claude-title: a first /rename after the workbench rename wins" \
  "$(printf '%s\n' 'exit 0' "$taken claude.title=\"from-claude\"")" \
  "$(title "$(named herdr-cleanup 'Fix pane header labels' '')" UserPromptSubmit from-claude)"
# The terminal's title already read from-claude when the workbench renamed it.
check "claude-title: a /rename before the workbench rename loses" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(named herdr-cleanup from-claude old)" UserPromptSubmit from-claude)"
check "claude-title: a rename to the name Claude Code has is only dropped" \
  "$(printf '%s\n' 'exit 0' "$taken")" \
  "$(title "$(named same old same)" UserPromptSubmit same)"
# A label from before this hook existed: no base, no recorded name.
check "claude-title: a rename with nothing recorded is given" \
  "$(gives hyprland-boss; echo "$taken claude.title=\"hyprland-boss\"")" \
  "$(title "$(named hyprland-boss)" UserPromptSubmit new-sunshine)"
check "claude-title: a recorded name that isn't JSON counts as none" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title '{"agent.name":"herdr-cleanup","claude.title":"garbage"}' UserPromptSubmit new-sunshine)"

check "claude-title: no rename, a name not recorded yet is recorded" \
  "$(printf '%s\n' 'exit 0' 'label t7 claude.title="new-sunshine"')" \
  "$(title '{"agent.model":"Fable 5.2"}' UserPromptSubmit new-sunshine)"
check "claude-title: no rename, a session never named is recorded as such" \
  "$(printf '%s\n' 'exit 0' 'label t7 claude.title=""')" "$(title '{}' UserPromptSubmit)"
check "claude-title: no rename and nothing new labels nothing" "exit 0" \
  "$(title '{"claude.title":"\"new-sunshine\""}' UserPromptSubmit new-sunshine)"
check "claude-title: a terminal without labels" \
  "$(printf '%s\n' 'exit 0' 'label t7 claude.title=""')" "$(title null UserPromptSubmit)"

for source in startup resume fork; do
  check "claude-title: SessionStart $source takes a rename" \
    "$(gives herdr-cleanup SessionStart; echo "$taken claude.title=\"herdr-cleanup\"")" \
    "$(title "$(named herdr-cleanup old old)" SessionStart old "$source")"
done
# Claude Code ignores a title from these: the rename waits for the next prompt.
for source in clear compact; do
  check "claude-title: SessionStart $source keeps a rename, records the name" \
    "$(printf '%s\n' 'exit 0' 'label t7 claude.title=""')" \
    "$(title "$(named herdr-cleanup old old)" SessionStart '' "$source")"
done
check "claude-title: and the prompt after a /clear takes it" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(named herdr-cleanup old '')" UserPromptSubmit)"
# The hook's session is s-1. The rename was made over a session never named,
# which is when a session that isn't named either would otherwise be given it.
for_session() { named herdr-cleanup 'Fix pane header labels' '' | jq -c --arg s "$1" '. + {"agent.name_session": $s}'; }
dropped="$(printf '%s\n' 'exit 0' "$taken")"
check "claude-title: a rename reaches the session it was made for" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(for_session s-1)" UserPromptSubmit)"
check "claude-title: and that session resumed" \
  "$(gives herdr-cleanup SessionStart; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(title "$(for_session s-1)" SessionStart '' resume)"
check "claude-title: a new chat in the terminal isn't given another session's rename" "$dropped" \
  "$(title "$(for_session s-0)" SessionStart '' startup)"
check "claude-title: nor is another session resumed there" "$dropped" \
  "$(title "$(for_session s-0)" SessionStart '' resume)"
check "claude-title: nor the chat after a /clear, at once" "$dropped" \
  "$(title "$(for_session s-0)" SessionStart '' clear)"
check "claude-title: nor its first prompt" "$dropped" \
  "$(title "$(for_session s-0)" UserPromptSubmit)"
check "claude-title: any other event only records the name" \
  "$(printf '%s\n' 'exit 0' 'label t7 claude.title="old"')" \
  "$(title "$(named herdr-cleanup)" Stop old)"

odd='Fix "é" & \back $(x) 日本'
check "claude-title: a name with quotes, a backslash and unicode comes out as JSON" "$odd" \
  "$(title "$(named "$odd")" UserPromptSubmit | head -n 1 | jq -r .hookSpecificOutput.sessionTitle)"
check "claude-title: and is recorded whole" "$taken claude.title=$(jq -nc --arg n "$odd" '$n')" \
  "$(title "$(named "$odd")" UserPromptSubmit | tail -n 1)"
check "claude-title: a prompt longer than an argument may be" "$(gives herdr-cleanup | head -n 1)" \
  "$(head -c 300000 /dev/zero | tr '\0' a >"$work/long"; PROMPT_FILE="$work/long" title "$(named herdr-cleanup)" UserPromptSubmit | head -n 1)"

check "claude-title: the core not answering, nothing printed, the prompt goes on" "exit 0" \
  "$(HC_GET_FAILS=1 title "$(named herdr-cleanup)" UserPromptSubmit)"
check "claude-title: a label that can't be set, the name is still given" \
  "$(gives herdr-cleanup; echo "$taken claude.title=\"herdr-cleanup\"")" \
  "$(HC_LABEL_FAILS=1 title "$(named herdr-cleanup)" UserPromptSubmit)"
check "claude-title: input that isn't JSON, nothing printed, the prompt goes on" "exit 0" \
  "$(: >"$HC_LOG"; echo 'not json' | TITLE_LABELS="$(named herdr-cleanup)" HC_TERMINAL_ID=t7 PATH="$work/titlebin:$PATH" \
    bash -euo pipefail "$scripts/claude-title.sh"; echo "exit $?"; cat "$HC_LOG")"
check "claude-title: outside herdr, nothing" "exit 0" \
  "$(: >"$HC_LOG"; echo '{"hook_event_name":"UserPromptSubmit"}' | (unset HC_TERMINAL_ID; PATH="$work/titlebin:$PATH" \
    bash -euo pipefail "$scripts/claude-title.sh"; echo "exit $?"); cat "$HC_LOG")"

# Claude Code would read anything agent-ask printed on this event as hook output.
check "agent-ask: prints nothing on UserPromptSubmit" "" \
  "$(echo '{"hook_event_name":"UserPromptSubmit","prompt":"hi"}' | HC_TERMINAL_ID=t2 bash -euo pipefail "$scripts/agent-ask.sh")"

# ---- claude-session.sh ----
# `session start|end` with the hook's JSON on stdin: what it printed, its exit
# status, then every `hc` argument it passed.
session() { # start|end, the hook's JSON
  : >"$HC_LOG"
  echo "$2" | HC_TERMINAL_ID=t3 bash -euo pipefail "$scripts/claude-session.sh" "$1"
  echo "exit $?"
  cat "$HC_LOG"
}
quit='label t3 claude.session= agent.keep_warm= agent.warm_state= agent.warm_failed= ls --json'
check "claude-session: a start labels the terminal with the session" "$(printf '%s\n' 'exit 0' label t3 claude.session=s-1)" \
  "$(session start '{"session_id":"s-1","hook_event_name":"SessionStart"}')"
check "claude-session: a start doesn't touch the keep-warm switch" "0" \
  "$(session start '{"session_id":"s-1"}' | grep -c warm || true)"
check "claude-session: a start with no session id, nothing" "exit 0" "$(session start '{}')"
check "claude-session: /exit forgets the session and turns keep-warm off" "$(printf '%s\n' 'exit 0' $quit)" \
  "$(session end '{"session_id":"s-1","reason":"prompt_input_exit"}')"
check "claude-session: /logout does the same" "$(printf '%s\n' 'exit 0' $quit)" \
  "$(session end '{"session_id":"s-1","reason":"logout"}')"
check "claude-session: the quit labels this terminal first, in one call" "1 label t3" \
  "$(session end '{"reason":"prompt_input_exit"}' | grep -c '^label$' | tr '\n' ' '; sed -n '1,2p' "$HC_LOG" | tr '\n' ' ' | sed 's/ $//')"

# The keep-warm branch. `hc get <t>` answers with $TERMS[<t>] (`hc get --json`
# cut to what the script reads), `hc ls` with $TERMS_LS (`hc ls --json`, as
# herdr-core 0.1.19 prints it: no labels); every call is logged on one line.
mkdir "$work/treebin"
cat >"$work/treebin/hc" <<FAKE
#!$BASH
echo "\$*" >>"\$HC_LOG"
case \$1 in
  get)
    [ -z "\${HC_GET_FAILS:-}" ] || exit 1
    jq -ec --arg t "\$2" '.[\$t]' <<<"\$TERMS"
    ;;
  ls) printf '%s\n' "\$TERMS_LS" ;;
esac
FAKE
chmod +x "$work/treebin/hc"
tree() { # start|end, the hook's JSON; prints the hc calls
  : >"$HC_LOG"
  echo "$2" | HC_TERMINAL_ID=t3 PATH="$work/treebin:$PATH" bash -euo pipefail "$scripts/claude-session.sh" "$1"
  cat "$HC_LOG"
}
born='{"session_id":"s-1","hook_event_name":"SessionStart","source":"startup"}'
warm_parent='{"t3":{"address":"t3","parent":"t1","labels":{}},"t1":{"address":"t1","labels":{"agent.keep_warm":"1"}}}'
check "claude-session: a sub-agent born under a kept-warm agent starts warm" \
  "$(printf '%s\n' 'get t3 --json' 'get t1 --json' 'label t3 agent.keep_warm=1' 'label t3 claude.session=s-1')" \
  "$(TERMS=$warm_parent tree start "$born")"
check "claude-session: under an agent that isn't, it starts off" \
  "$(printf '%s\n' 'get t3 --json' 'get t1 --json' 'label t3 claude.session=s-1')" \
  "$(TERMS='{"t3":{"parent":"t1","labels":{}},"t1":{"labels":{"agent.keep_warm":""}}}' tree start "$born")"
for source in resume clear compact fork; do
  check "claude-session: a '$source' start copies nothing" "label t3 claude.session=s-1" \
    "$(TERMS=$warm_parent tree start "{\"session_id\":\"s-1\",\"source\":\"$source\"}")"
done
check "claude-session: a second Claude Code in the terminal (claude -p) copies nothing" \
  "$(printf '%s\n' 'get t3 --json' 'label t3 claude.session=s-2')" \
  "$(TERMS='{"t3":{"parent":"t1","labels":{"claude.session":"s-1"}},"t1":{"labels":{"agent.keep_warm":"1"}}}' \
    tree start '{"session_id":"s-2","source":"startup"}')"
check "claude-session: a parent on another machine isn't asked" \
  "$(printf '%s\n' 'get t3 --json' 'label t3 claude.session=s-1')" \
  "$(TERMS='{"t3":{"parent":"nexus/t1","labels":{}}}' tree start "$born")"
check "claude-session: a terminal nobody started copies nothing" \
  "$(printf '%s\n' 'get t3 --json' 'label t3 claude.session=s-1')" \
  "$(TERMS='{"t3":{"parent":null,"labels":{}}}' tree start "$born")"
check "claude-session: hc get failing still labels the session" \
  "$(printf '%s\n' 'get t3 --json' 'label t3 claude.session=s-1')" \
  "$(HC_GET_FAILS=1 TERMS=$warm_parent tree start "$born")"
# t3 > t4 (Claude Code) > t5 (zsh) > t6 (Claude Code); t3 > t7 (opencode);
# t8 under t4 has ended; t9 is another agent's.
ls_tree='{"terminals":[
  {"address":"t3","agent":"claude-code","state":"live"},
  {"address":"t4","agent":"claude-code","parent":"t3","state":"live"},
  {"address":"t5","agent":"zsh","parent":"t4","state":"live"},
  {"address":"t6","agent":"claude-code","parent":"t5","state":"live"},
  {"address":"t7","agent":"opencode","parent":"t3","state":"live"},
  {"address":"t8","agent":"claude-code","parent":"t4","state":"finished"},
  {"address":"t9","agent":"claude-code","parent":"t1","state":"live"}]}'
check "claude-session: /exit turns the switch off on the Claude Code agents under it, at any depth" \
  "$(printf '%s\n' 'label t3 claude.session= agent.keep_warm= agent.warm_state= agent.warm_failed=' 'ls --json' \
    'label t4 agent.keep_warm= agent.warm_state= agent.warm_failed=' 'label t6 agent.keep_warm= agent.warm_state= agent.warm_failed=')" \
  "$(TERMS_LS=$ls_tree tree end '{"reason":"prompt_input_exit"}')"
check "claude-session: an end that isn't a quit leaves the branch alone" "" \
  "$(TERMS_LS=$ls_tree tree end '{"reason":"other"}')"
# A session that carries on keeps its label, and its switch with it.
for reason in other clear resume bypass_permissions_disabled something_new; do
  check "claude-session: an end by '$reason' keeps the session and the switch" "exit 0" \
    "$(session end "{\"session_id\":\"s-1\",\"reason\":\"$reason\"}")"
done
check "claude-session: an end with no reason keeps them" "exit 0" "$(session end '{"session_id":"s-1"}')"
check "claude-session: an end that isn't JSON keeps them, and the hook passes" "exit 0" "$(session end 'not json')"
check "claude-session: no stdin at all, the hook passes" "exit 0" "$(session end '')"
check "claude-session: an unknown verb, nothing" "exit 0" "$(session resume '{"reason":"prompt_input_exit"}')"
check "claude-session: outside herdr, a quit calls nothing" "exit 0" \
  "$(: >"$HC_LOG"; echo '{"reason":"prompt_input_exit"}' | (unset HC_TERMINAL_ID; bash -euo pipefail "$scripts/claude-session.sh" end; echo "exit $?"); cat "$HC_LOG")"
# The hook must pass even when hc fails (the core gone at shutdown).
mkdir "$work/failbin"
printf '#!%s\nexit 1\n' "$BASH" >"$work/failbin/hc"
chmod +x "$work/failbin/hc"
check "claude-session: hc failing doesn't fail the hook" "exit 0" \
  "$(echo '{"reason":"prompt_input_exit"}' | HC_TERMINAL_ID=t3 PATH="$work/failbin:$PATH" bash -euo pipefail "$scripts/claude-session.sh" end; echo "exit $?")"
check "claude-session: prints nothing" "" \
  "$(echo '{"session_id":"s-1","reason":"prompt_input_exit"}' | HC_TERMINAL_ID=t3 bash -euo pipefail "$scripts/claude-session.sh" end)"

# ---- keys.jq ----

keys=$(
  cat <<'EOF'
{
  "global": {
    "ctrl-shift-p": "app.palette",
    "ctrl-shift-d": { "command": "pane.split", "args": { "direction": "right" } },
    "ctrl-shift-e": "pane.split:down",
    "ctrl-shift-z": "pane.zoom",
    "alt-h": "pane.go:left",
    "alt-shift-h": "pane.swap:left",
    "f2": "tab.rename",
    "ctrl-shift-w": "tab.close",
    "ctrl-shift-x": "pane.close",
    "ctrl-shift-t": "tab.new",
    "ctrl-1": { "command": "space.select", "args": { "index": 1 } }
  },
  "terminal": { "ctrl-shift-c": "copy" }
}
EOF
)
bound=$(jq -f "$scripts/keys.jq" <<<"$keys")
kept='[.global["ctrl-1"], .global["ctrl-shift-t"], .terminal]'
check "keys.jq drops what splits, zooms, moves between panes or names a tab" \
  'ctrl-1 ctrl-` ctrl-shift-p ctrl-shift-t ctrl-shift-w ctrl-shift-x' "$(jq -r '.global | keys | join(" ")' <<<"$bound")"
check "keys.jq: both close keys close the terminal on screen" "status-bar.close status-bar.close" \
  "$(jq -r '.global | .["ctrl-shift-w"] + " " + .["ctrl-shift-x"]' <<<"$bound")"
check "keys.jq: ctrl-\` is the floating shell" "status-bar.float" "$(jq -r '.global["ctrl-`"]' <<<"$bound")"
check "keys.jq leaves the other bindings and sections as they are" "$(jq -cS "$kept" <<<"$keys")" "$(jq -cS "$kept" <<<"$bound")"
check "keys.jq changes nothing the second time" "$(jq -S . <<<"$bound")" "$(jq -S -f "$scripts/keys.jq" <<<"$bound")"

exit "$failed"
