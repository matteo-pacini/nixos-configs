{
  config,
  lib,
  pkgs,
  ...
}:
# After pipewire's share/pipewire/filter-chain/source-rnnoise.conf, in mono:
# maicord records one channel.
#
# maicord has no noise suppression of its own on Linux and leaves it to the
# audio server, so it records from this source, picked in its microphone
# setting. It is a separate source, not the default, so other programs keep
# the raw microphone. RNNoise rather than DeepFilterNet: this chain runs in
# the PipeWire daemon, and DeepFilterNet's LADSPA plugin panics once its
# processing falls a second behind, which would take PipeWire down.
{
  config = lib.mkIf config.custom.desk.audio.voiceMic {
    services.pipewire.extraLadspaPackages = [ pkgs.rnnoise-plugin.ladspa ];

    services.pipewire.extraConfig.pipewire."45-voice-mic" = {
      "context.modules" = [
        {
          name = "libpipewire-module-filter-chain";
          flags = [ "nofail" ];
          args = {
            "node.description" = "Voice (noise suppressed)";
            "media.name" = "Voice (noise suppressed)";
            "filter.graph" = {
              nodes = [
                {
                  type = "ladspa";
                  name = "rnnoise";
                  plugin = "librnnoise_ladspa";
                  label = "noise_suppressor_mono";
                  # Checked by ear on the Blue microphone; the plugin's
                  # default grace period is 500 ms.
                  control = {
                    "VAD Threshold (%)" = 50.0;
                    "VAD Grace Period (ms)" = 200;
                  };
                }
              ];
            };
            # RNNoise is built for 48 kHz, and BrightFalls' graph runs at the
            # first stream's rate (hosts/BrightFalls/audio). A fixed rate makes
            # the plugin run at 48 kHz; both halves resample at the edges.
            "audio.rate" = 48000;
            "audio.position" = [ "MONO" ];
            # No target: the capture half records from the default input.
            # filter-chain gives both halves one node.link-group, and
            # WirePlumber never links nodes of one link group to each other,
            # so the capture half never records from this source.
            "capture.props" = {
              "node.name" = "effect_input.voice-mic";
              "node.passive" = true;
            };
            "playback.props" = {
              "node.name" = "effect_output.voice-mic";
              "media.class" = "Audio/Source";
              # Below every hardware input: the default only when picked by hand
              # or when no other input exists.
              "priority.session" = 1;
            };
          };
        }
      ];
    };
  };
}
