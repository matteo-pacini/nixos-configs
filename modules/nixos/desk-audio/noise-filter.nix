{
  config,
  lib,
  pkgs,
  ...
}:
# RNNoise in front of the default input, as a WirePlumber smart filter.
#
# maicord has no noise suppression of its own on Linux and leaves it to the
# audio server. A smart filter with no target sits in front of whatever source
# is the default (filter.smart in WirePlumber's docs, policies/smart_filters):
# a program recording from the default is linked to this filter's output and
# the filter to the real input, and a default change moves only the filter's
# own capture. So programs and the audio panel keep seeing one input, and
# WirePlumber never picks the filter as the default. Asahi's microphone chain
# on Apple silicon is a plain filter-chain whose output is an ordinary source,
# so this filter sits after it.
#
# RNNoise rather than DeepFilterNet: this chain runs in the PipeWire daemon,
# and DeepFilterNet's LADSPA plugin panics once its processing falls a second
# behind, which would take PipeWire down.
#
# On/off is the Props param "sw:Add" on effect_input.rnnoise, 1 for on and 0
# for off, set by the desk at run time; the filter stays linked either way, so
# a recording in progress keeps its input. The switch crossfades the denoised
# and dry paths over 30 ms: a hard switch between them clicks.
{
  config = lib.mkIf config.custom.desk.audio.noiseFilter {
    services.pipewire.extraLadspaPackages = [ pkgs.rnnoise-plugin.ladspa ];

    services.pipewire.extraConfig.pipewire."45-noise-filter" = {
      "context.modules" = [
        {
          name = "libpipewire-module-filter-chain";
          flags = [ "nofail" ];
          args = {
            "node.description" = "Noise suppression";
            "media.name" = "Noise suppression";
            "filter.graph" = {
              nodes = [
                # A graph input feeds one port; copy splits it into the
                # denoised and dry paths.
                {
                  type = "builtin";
                  name = "split";
                  label = "copy";
                }
                {
                  type = "ladspa";
                  name = "rnnoise";
                  plugin = "librnnoise_ladspa";
                  label = "noise_suppressor_mono";
                  # Checked by ear on the Blue microphone. The plugin holds
                  # back its output by the retroactive grace period (default
                  # 100 ms) on top of its 10 ms blocks.
                  control = {
                    "VAD Threshold (%)" = 50.0;
                    "VAD Grace Period (ms)" = 200;
                    "Retroactive VAD Grace (ms)" = 0;
                  };
                }
                # sw:Add is the switch; swi = 1 - sw; dur is the crossfade
                # length. They reach the ramps through control links: in
                # PipeWire 1.6 the ramp's own controls have no range and are
                # clamped to 0.
                # WAIT-FOR version: pipewire >= 1.7.0: https://gitlab.freedesktop.org/pipewire/pipewire/-/commit/1344bec7bbd7bf47ae132e14aaca6377276ced8d
                {
                  type = "builtin";
                  name = "sw";
                  label = "linear";
                  control.Add = 1.0;
                }
                {
                  type = "builtin";
                  name = "swi";
                  label = "linear";
                  control = {
                    Mult = -1.0;
                    Add = 1.0;
                  };
                }
                {
                  type = "builtin";
                  name = "dur";
                  label = "linear";
                  control.Add = 0.03;
                }
                # Each ramp moves from Start to Stop over the duration, from
                # wherever it is when they change.
                {
                  type = "builtin";
                  name = "nr";
                  label = "ramp";
                }
                {
                  type = "builtin";
                  name = "dry";
                  label = "ramp";
                }
                {
                  type = "builtin";
                  name = "nrmul";
                  label = "mult";
                }
                {
                  type = "builtin";
                  name = "drymul";
                  label = "mult";
                }
                {
                  type = "builtin";
                  name = "mix";
                  label = "mixer";
                }
              ];
              links = [
                {
                  output = "sw:Notify";
                  input = "swi:Control";
                }
                {
                  output = "sw:Notify";
                  input = "nr:Stop";
                }
                {
                  output = "swi:Notify";
                  input = "nr:Start";
                }
                {
                  output = "swi:Notify";
                  input = "dry:Stop";
                }
                {
                  output = "sw:Notify";
                  input = "dry:Start";
                }
                {
                  output = "dur:Notify";
                  input = "nr:Duration (s)";
                }
                {
                  output = "dur:Notify";
                  input = "dry:Duration (s)";
                }
                {
                  output = "split:Out";
                  input = "rnnoise:Input";
                }
                {
                  output = "split:Out";
                  input = "drymul:In 1";
                }
                {
                  output = "dry:Out";
                  input = "drymul:In 2";
                }
                {
                  output = "rnnoise:Output";
                  input = "nrmul:In 1";
                }
                {
                  output = "nr:Out";
                  input = "nrmul:In 2";
                }
                {
                  output = "nrmul:Out";
                  input = "mix:In 1";
                }
                {
                  output = "drymul:Out";
                  input = "mix:In 2";
                }
              ];
              inputs = [ "split:In" ];
              outputs = [ "mix:Out" ];
            };
            # RNNoise is built for 48 kHz, and BrightFalls' graph runs at the
            # first stream's rate (hosts/BrightFalls/audio). A fixed rate makes
            # the plugin run at 48 kHz; both halves resample at the edges.
            "audio.rate" = 48000;
            # Stereo, with the mono graph run once per channel (filter-chain
            # duplicates a graph to the stream's channel count, and a control
            # set by name reaches every copy). A recording from the default
            # microphone is routed through this filter, the audio panel's level
            # meter included, and Quickshell's meter reads nothing when the
            # stream's channels differ from the microphone's. The desk's
            # microphones are stereo; a mono one (Asahi's internal) gets no
            # level in the panel.
            "audio.position" = [
              "FL"
              "FR"
            ];
            "capture.props" = {
              "node.name" = "effect_input.rnnoise";
              "node.passive" = true;
            };
            # The filter.smart properties go on the main node, which for a
            # filter in front of a source is the playback side. No
            # filter.smart.target: the target is the default source.
            "playback.props" = {
              "node.name" = "effect_output.rnnoise";
              "media.class" = "Audio/Source";
              "filter.smart" = true;
              "filter.smart.name" = "rnnoise";
            };
          };
        }
      ];
    };
  };
}
