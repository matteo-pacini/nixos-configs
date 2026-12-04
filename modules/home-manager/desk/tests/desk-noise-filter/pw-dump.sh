#!/usr/bin/env bash
# Fake pw-dump for the desk-noise-filter check: prints $FAKE/graph.json (a
# pw-dump array) and logs the call. No graph file: pw-dump fails, as with
# PipeWire down.
echo "pw-dump $*" >>"$FAKE/log"
[[ -f $FAKE/graph.json ]] || exit 1
cat "$FAKE/graph.json"
