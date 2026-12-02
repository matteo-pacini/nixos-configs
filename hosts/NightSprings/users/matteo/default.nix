{ pkgs, ... }:
{
  imports = [
    ./zsh.nix
    ./git.nix
    ./browser.nix
  ];

  home.username = "matteo";
  home.homeDirectory = "/Users/matteo";

  home.packages = with pkgs; [
    coreutils
    rsync
    tree
    yt-dlp
    mosh
    age
    gh
    rotate-github-key
    loopwm
  ];
  custom.herdr.enable = true;
  custom.herdr.desktop = true;
  custom.herdr.workbench.enable = true;

  home.stateVersion = "26.05";

  programs.home-manager.enable = true;

  dracula.firefox.enable = true;
}
