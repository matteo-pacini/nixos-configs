# The desk dock's audio devices, shared by every host the dock's KVM switches
# to: the Schiit Modi 2 DAC (driving a Magni 2 and HD650) and the Blue
# microphone. Every rule matches those USB devices by name, so a host without
# the dock attached is unaffected. Host-wide PipeWire settings (clock rates,
# quantum) stay with each host.
{ config, lib, ... }:
let
  cfg = config.custom.desk.audio.dock;
in
{
  imports = [
    ./surround.nix
    ./noise-filter.nix
  ];

  options.custom.desk.audio.noiseFilter = lib.mkEnableOption ''
    DeepFilterNet noise suppression in front of one input (noise-filter.nix):
    a WirePlumber smart filter, so programs recording from that input get it
    with nothing to pick. The desk picks the input, or none, at run time; it
    is off for every input after a reboot
  '';

  options.custom.desk.audio.dock = {
    enable = lib.mkEnableOption "the WirePlumber rules for the desk dock's Modi 2 DAC and Blue microphone";
    surround = lib.mkEnableOption ''
      the two HRIR virtual surround sinks that play through the Modi 2
      (surround.nix). They exist with or without the Modi, and WirePlumber
      keeps a default picked by hand (audio-output-cycle) for as long as the
      picked node exists, so a host with other outputs would stay on a
      surround sink feeding nothing after the dock leaves, instead of falling
      back to its own speakers. Enable it only on a host whose only output is
      the Modi
    '';
  };

  config = lib.mkIf cfg.enable {
    # The audio panel's "Set in Nix" rows (modules/nixos/desk.nix) report the
    # rules below for these two nodes.
    custom.desk.audio.output = lib.mkDefault {
      node = "alsa_output.usb-Schiit_Audio_USB_Modi_Device-00.analog-stereo";
      label = "Modi";
    };
    custom.desk.audio.input = lib.mkDefault {
      node = "alsa_input.usb-Generic_Blue_Microphones-00.analog-stereo";
      label = "Blue Microphones";
    };

    # Per-device rule for the Modi 2.
    #
    # Hardware facts that drive it:
    #   - Modi 2 (regular): C-Media CM6631A USB receiver, AKM AK4396 DAC.
    #   - Linux/macOS max is 24-bit / 96 kHz; 192 kHz needs Schiit's Windows
    #     "Expert Mode" driver and is unreachable here.
    #   - Native rates: 44.1, 48, 88.2, 96 kHz @ 16/24-bit.
    #
    # audio.format = S24LE        Modi 2 is a 24-bit DAC; padding 16-bit content
    #                             with zeros is mathematically lossless.
    # audio.rate   = 0            Follow the graph rate instead of locking the
    #                             node to a single rate (which would force
    #                             resampling of every other rate to that one).
    # audio.allowed-rates         DAC's actual native capability; constrains the
    #                             follow behaviour so an off-list rate (e.g.
    #                             192 kHz) cleanly resamples to 96 kHz instead
    #                             of being attempted on hardware that can't.
    #
    # The profile sets trim the Modi and the mic to the one direction each is
    # used for.
    services.pipewire.wireplumber.extraConfig."50-alsa-config" = {
      "monitor.alsa.rules" = [
        {
          matches = [
            {
              "node.name" = "~alsa_output.usb-Schiit_Audio_USB_Modi.*";
            }
          ];
          actions = {
            "update-props" = {
              "audio.format" = "S24LE";
              "audio.rate" = 0;
              "audio.allowed-rates" = "44100,48000,88200,96000";
              "node.description" = "Modi 2 (Stereo)";
            };
          };
        }
        {
          matches = [
            {
              "device.name" = "alsa_card.usb-Schiit_Audio_USB_Modi_Device-00";
            }
          ];
          actions = {
            "update-props" = {
              "device.description" = "Modi 2";
              "device.profile-set" = "${./profile-sets/modi.conf}";
              "api.acp.disable-pro-audio" = true;
            };
          };
        }
        {
          matches = [
            {
              "device.name" = "~alsa_card.usb-Generic_Blue_Microphones.*";
            }
          ];
          actions = {
            "update-props" = {
              "device.profile-set" = "${./profile-sets/blue.conf}";
              "api.acp.disable-pro-audio" = true;
            };
          };
        }
        # Default input whenever it is plugged in: ALSA gives USB inputs equal
        # priority, so without this the BRIO webcam ties with it.
        {
          matches = [
            {
              "node.name" = "~alsa_input.usb-Generic_Blue_Microphones.*";
            }
          ];
          actions = {
            "update-props" = {
              "priority.session" = 3000;
            };
          };
        }
      ];
    };
  };
}
