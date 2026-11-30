{ pkgs, ... }:
{
  hardware.steam-hardware.enable = true;

  # Aurora's overlay makes pkgs.steam its native ARM64 client launcher;
  # proton = null leaves out its bundled Aurora-Proton.
  # No gamescope: it fails on Apple's split display and render DRM devices,
  # which have no primary node for it to open.
  # WATCH: https://github.com/ValveSoftware/gamescope/issues/1966
  programs.steam = {
    enable = true;
    package = pkgs.steam.override { proton = null; };
  };

  # Aurora turns GameMode on only in its KDE and GNOME profiles, not on
  # "minimal". No disable_splitlock: split lock detection is x86-only.
  programs.gamemode = {
    enable = true;
    enableRenice = true;
    settings = {
      general = {
        renice = 10;
      };
    };
  };
}
