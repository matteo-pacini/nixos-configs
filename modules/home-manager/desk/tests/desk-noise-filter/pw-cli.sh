#!/usr/bin/env bash
# Fake pw-cli for the desk-noise-filter check: logs the call, and for
# `set-param <node.name> Props '{ params = [ "sw:Add" <v> ] }'` writes <v>
# into that node's Props params in $FAKE/graph.json, as the filter does. With
# $FAKE/ignore present it changes nothing (a filter that does not take the
# value).
echo "pw-cli $*" >>"$FAKE/log"
[[ $1 == set-param && $3 == Props && ! -e $FAKE/ignore ]] || exit 0
v=$(sed -n 's/.*"sw:Add" \([0-9.]*\).*/\1/p' <<<"$4")
[[ -n $v ]] || exit 1
jq --arg n "$2" --argjson v "$v" '
  map(if .info.props."node.name" == $n then
        .info.params.Props |= map(if .params then .params |= (
          . as $p | [range(0; length; 2) as $i | $p[$i], (if $p[$i] == "sw:Add" then $v else $p[$i + 1] end)]
        ) else . end)
      else . end)' "$FAKE/graph.json" >"$FAKE/graph.new"
mv "$FAKE/graph.new" "$FAKE/graph.json"
