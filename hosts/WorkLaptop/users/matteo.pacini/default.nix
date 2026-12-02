{
  pkgs,
  ...
}:
{
  imports = [
    ./zsh.nix
    ./git.nix
    ./browser.nix
  ];

  home.username = "matteo.pacini";
  home.homeDirectory = "/Users/matteo.pacini";

  home.packages = with pkgs; [
    coreutils
    tree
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
