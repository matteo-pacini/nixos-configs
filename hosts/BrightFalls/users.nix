{ pkgs, ... }:
{
  programs.zsh.enable = true;

  programs.command-not-found.enable = true;

  users.users."matteo" = {
    isNormalUser = true;
    uid = 1000;
    # herdr-core's user services must keep running without a login session.
    linger = true;
    extraGroups = [
      "wheel"
      "networkmanager"
      "audio"
      "video"
      "input"
      "corectrl"
      "docker"
      "kvm"
      "gamemode"
    ];
    shell = pkgs.zsh;
  };
}
