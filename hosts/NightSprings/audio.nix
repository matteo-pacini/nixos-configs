# NightSprings-NixOS' audio on top of Aurora's (asahi-audio's speaker and
# microphone filter chains, speakersafetyd), which this file leaves alone.
#
# Default devices, by WirePlumber's priority.session while no default picked
# by hand is available (WirePlumber 0.5 prefers the current and past picks):
#   outputs: the dock's Modi 2 (1109, WirePlumber's own value for a USB analog
#            output) > Aurora's speakers (audio_effect.j316-convolver, 850)
#            > the DisplayPort/HDMI sinks (lowered here from 1009);
#   inputs:  the dock's Blue mic (3000, modules/nixos/desk-audio) > Aurora's
#            internal mic (effect_output.j316-mic, 2005).
# The headphone jack (1009) counts only while something is plugged in.
{
  custom.desk.audio = {
    dock.enable = true;
    # The Audio panel's "Set in Nix" rows; the node names are BrightFalls'.
    output = {
      node = "alsa_output.usb-Schiit_Audio_USB_Modi_Device-00.analog-stereo";
      label = "Modi";
    };
    input = {
      node = "alsa_input.usb-Generic_Blue_Microphones-00.analog-stereo";
      label = "Blue Microphones";
    };
  };

  # module-x11-bell crashes PipeWire when Xwayland exits at session end
  # (https://gitlab.freedesktop.org/pipewire/pipewire/-/issues/2834). Only
  # the bell of Xwayland clients is lost.
  services.pipewire.extraConfig.pipewire."10-no-x11-bell"."context.properties"."module.x11.bell" =
    false;

  # Below the speakers, so a monitor's audio is only ever the default by
  # hand. Matches the sinks of both apple_dcp cards ("Apple DisplayPort").
  services.pipewire.wireplumber.extraConfig."50-alsa-config" = {
    "monitor.alsa.rules" = [
      {
        matches = [
          {
            "node.name" = "~alsa_output.*";
            "api.alsa.card.name" = "Apple DisplayPort";
          }
        ];
        actions = {
          "update-props" = {
            "priority.session" = 800;
          };
        };
      }
    ];
  };
}
