#!/usr/bin/env bash
# Fake pw-dump for the desk-noise-filter check: prints $FAKE/graph.json (a
# pw-dump array), the objects whose node.name is the argument when one is
# given, and logs the call. No graph file: an empty graph.
echo "pw-dump $*" >>"$FAKE/log"
graph=$FAKE/graph.json
[[ -f $graph ]] || graph=<(echo '[]')
if [[ $# -gt 0 ]]; then
  jq --arg n "$1" '[.[] | select(.info.props."node.name" == $n)]' "$graph"
else
  cat "$graph"
fi
