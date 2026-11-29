{ lib, pkgs, ... }:
{
  imports = [
    ./zsh.nix
    ./git.nix
    ./browser.nix
    ./hyprland.nix
  ];

  home.username = "matteo";
  home.homeDirectory = "/home/matteo";

  home.packages = with pkgs; [
    coreutils
    rsync
    tree
    yt-dlp
    mosh
    age
    gh
    rotate-github-key
  ];
  custom.nvf.enable = true;
  custom.nushell.enable = true;
  custom.starship.enable = true;
  custom.ghostty.enable = true;
  custom.claude-code.enable = true;
  custom.codex.enable = true;
  custom.opencode.enable = true;
  custom.herdr.enable = true;
  custom.herdr.desktop = true;
  custom.herdr.workbench.enable = true;
  custom.hex.enable = true;
  custom.mpv.enable = true;
  custom.mpv.jellyfinShim.enable = true;

  # The shared mpv module pins Vulkan to a discrete GPU; this Mac has only
  # the integrated one.
  programs.mpv.extraMakeWrapperArgs = lib.mkForce [ ];
  systemd.user.services.jellyfin-mpv-shim.Service.Environment = lib.mkForce [ ];

  home.stateVersion = "26.05";

  programs.home-manager.enable = true;

  dracula = {
    eza.enable = true;
    fzf.enable = true;
    bat.enable = true;
    firefox.enable = true;
  };
}
