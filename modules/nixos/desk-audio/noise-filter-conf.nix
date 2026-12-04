{
  writeShellApplication,
  writeText,
  jq,
  deepfilternet,
}:
# desk-noise-filter-conf: the noise filter's PipeWire conf (noise-filter.nix),
# made from the desk's state file.
#
#   desk-noise-filter-conf check <state>         exit 0 if <state> names a target, 1 if not
#   desk-noise-filter-conf write <state> <conf>  write the conf for that target, or exit 1
#
# <state> is {"target": "<node.name>", "position": ["FL", "FR"]}: the
# microphone to filter and its own channel positions. A missing, unreadable
# or malformed file, an empty target or an empty position list names no
# target.
let
  # Everything in the conf but the target and its channels, which write adds.
  template = writeText "desk-noise-filter.json" (
    builtins.toJSON {
      "context.properties"."log.level" = 2;
      "context.spa-libs" = {
        "audio.convert.*" = "audioconvert/libspa-audioconvert";
        "support.*" = "support/libspa-support";
      };
      "context.modules" = [
        {
          name = "libpipewire-module-rt";
          flags = [
            "ifexists"
            "nofail"
          ];
        }
        { name = "libpipewire-module-protocol-native"; }
        { name = "libpipewire-module-client-node"; }
        { name = "libpipewire-module-adapter"; }
        {
          name = "libpipewire-module-filter-chain";
          args = {
            "node.description" = "Noise filter";
            "media.name" = "Noise filter";
            # The plugin runs only at 48 kHz: at any other rate its
            # instantiate fails. A fixed rate makes PipeWire resample at the
            # edges whatever the graph rate is.
            "audio.rate" = 48000;
            "filter.graph" = {
              nodes = [
                {
                  type = "ladspa";
                  name = "dfn";
                  plugin = "${deepfilternet}/lib/ladspa/libdeep_filter_ladspa.so";
                  label = "deep_filter_mono";
                  control."Attenuation Limit (dB)" = 100;
                }
              ];
              inputs = [ "dfn:Audio In" ];
            };
            "capture.props" = {
              "node.name" = "effect_input.noise-filter";
              "node.passive" = true;
              # While the target is missing, wait unlinked instead of
              # filtering the default microphone. Without linger,
              # WirePlumber destroys a dont-fallback stream whose target is
              # missing, and the filter-chain module unloads with it.
              "node.dont-fallback" = true;
              "node.linger" = true;
              "audio.position" = [ "MONO" ];
            };
            # The filter.smart properties go on the main node, which for a
            # filter in front of a source is the playback side.
            "playback.props" = {
              "node.name" = "effect_output.noise-filter";
              "media.class" = "Audio/Source";
              "filter.smart" = true;
              "filter.smart.name" = "noise-filter";
            };
          };
        }
      ];
    }
  );
in
writeShellApplication {
  name = "desk-noise-filter-conf";
  runtimeInputs = [ jq ];
  text = ''
    valid() {
      jq -e '(.target | type == "string" and length > 0)
        and (.position | type == "array" and length > 0 and all(type == "string" and length > 0))' \
        "$1" >/dev/null 2>&1
    }

    case "''${1:-}" in
    check)
      [[ $# -eq 2 ]] || exit 2
      valid "$2" || exit 1
      ;;
    write)
      [[ $# -eq 3 ]] || exit 2
      if ! valid "$2"; then
        echo "desk-noise-filter-conf: $2 names no target" >&2
        exit 1
      fi
      # One mono DFN instance; for a microphone with more channels, one copy
      # of its output per channel, so the filter's source has the
      # microphone's own channels.
      jq --slurpfile state "$2" '
        $state[0] as $s
        | ($s.position | length) as $n
        | ."context.modules" |= map(
            if .name == "libpipewire-module-filter-chain" then
              .args."filter.graph" += (
                if $n == 1 then
                  { outputs: ["dfn:Audio Out"] }
                else
                  {
                    nodes: (.args."filter.graph".nodes
                      + [range($n) as $i | { type: "builtin", name: "copy\($i)", label: "copy" }]),
                    links: [range($n) as $i | { output: "dfn:Audio Out", input: "copy\($i):In" }],
                    outputs: [range($n) as $i | "copy\($i):Out"]
                  }
                end)
              | .args."playback.props" += {
                  "filter.smart.target": { "node.name": $s.target },
                  "desk.noise-filter.target": $s.target,
                  "audio.position": $s.position
                }
            else . end)
      ' ${template} >"$3.tmp"
      mv "$3.tmp" "$3"
      ;;
    *)
      echo "usage: desk-noise-filter-conf check <state> | write <state> <conf>" >&2
      exit 2
      ;;
    esac
  '';
  meta.description = "Write the desk noise filter's PipeWire conf from its state file";
}
