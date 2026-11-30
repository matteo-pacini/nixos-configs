# NightSprings-NixOS' part of the desk's system half (modules/nixos/desk.nix):
# Hyprland under UWSM, greetd with autologin at the first login of a boot,
# and the services its shell uses. The user side is users/matteo/desk.nix.
{
  custom.desk = {
    enable = true;
    user = "matteo";
  };
}
