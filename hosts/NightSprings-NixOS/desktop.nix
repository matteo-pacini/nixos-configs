# NightSprings-NixOS' part of the desk's system half (modules/nixos/desk.nix):
# Hyprland under UWSM, greetd with autologin at the first login of a boot,
# and the services its shell uses. The user side is users/matteo/desk.nix.
{ pkgs, ... }:
{
  custom.desk = {
    enable = true;
    user = "matteo";
  };

  # brightnessctl's udev rule gives the video group write access to every
  # backlight (custom.desk.backlight) and the input group to every LED. It
  # acts when a device is added, at boot; where it has not, brightnessctl
  # falls back to logind's SetBrightness.
  services.udev.packages = [ pkgs.brightnessctl ];
}
