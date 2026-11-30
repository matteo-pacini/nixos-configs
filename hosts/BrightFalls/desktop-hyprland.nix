# BrightFalls' hardware settings for the desk's Hyprland session
# (modules/nixos/desk.nix).
{
  custom.desk = {
    enable = true;
    user = "matteo";
    # The DAC and the microphone whose rules modules/nixos/desk-audio sets.
    audio.output = {
      node = "alsa_output.usb-Schiit_Audio_USB_Modi_Device-00.analog-stereo";
      label = "Modi";
    };
    audio.input = {
      node = "alsa_input.usb-Generic_Blue_Microphones-00.analog-stereo";
      label = "Blue Microphones";
    };
  };

  # Stable card-node names for AQ_DRM_DEVICES, which is colon-separated and so
  # cannot take /dev/dri/by-path names. Card numbers are not stable across boots.
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="card*", ENV{DEVTYPE}=="drm_minor", KERNELS=="0000:07:00.0", SYMLINK+="dri/dgpu"
    SUBSYSTEM=="drm", KERNEL=="card*", ENV{DEVTYPE}=="drm_minor", KERNELS=="0000:0a:00.0", SYMLINK+="dri/igpu"
  '';

  # Nothing holds logind's handle-suspend-key or handle-power-key inhibitors,
  # so logind acts on the keys itself. The eGPU never comes
  # back from sleep, so it must not suspend on KEY_SLEEP, which the keyboards
  # and mouse advertise, or hibernate on a long press of it. A short press of
  # the power key opens the session menu (Quickshell) instead of powering off;
  # a long press still powers off.
  services.logind.settings.Login = {
    HandleSuspendKey = "ignore";
    HandleSuspendKeyLongPress = "ignore";
    HandlePowerKey = "ignore";
    HandlePowerKeyLongPress = "poweroff";
  };
}
