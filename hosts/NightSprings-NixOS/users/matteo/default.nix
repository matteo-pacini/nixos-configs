{ lib, pkgs, ... }:
{
  imports = [
    ./zsh.nix
    ./git.nix
    ./browser.nix
    ./desk.nix
    ./gaming.nix
  ];

  home.username = "matteo";
  home.homeDirectory = "/home/matteo";

  home.sessionVariables.NIXOS_OZONE_WL = "1";

  home.packages = with pkgs; [
    coreutils
    rsync
    tree
    yt-dlp
    mosh
    age
    gh
    rotate-github-key
    aria2
    _1password-gui
    telegram-desktop
    whatsie
    vulkan-tools
    mesa-demos
  ];
  custom.nvf.enable = true;
  custom.nushell.enable = true;
  custom.starship.enable = true;
  custom.ghostty.enable = true;
  programs.ghostty.settings.background-opacity = lib.mkForce 0.85;
  custom.claude-code.enable = true;
  custom.claude-code.chrome.enable = true;
  custom.codex.enable = true;
  custom.opencode.enable = true;
  custom.herdr.enable = true;
  custom.herdr.desktop = true;
  custom.herdr.workbench.enable = true;
  custom.herdr.workbench.nixpkgsPrs.enable = true;
  custom.hex.enable = true;
  custom.mpv.enable = true;
  custom.mpv.jellyfinShim.enable = true;
  # The shim closes to the tray only when a tray host is up, and the
  # Quickshell bar is it.
  systemd.user.services.jellyfin-mpv-shim.Unit.After = [ "quickshell.service" ];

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
