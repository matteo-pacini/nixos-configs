{ config, pkgs, ... }:
{
  # Accounts and the password come only from this config, so they survive an ephemeral /etc.
  users.mutableUsers = false;

  programs.zsh.enable = true;

  programs.command-not-found.enable = true;

  users.users."matteo" = {
    isNormalUser = true;
    uid = 1000;
    # herdr-core's user services must keep running without a login session.
    linger = true;
    hashedPasswordFile = config.age.secrets."brightfalls/matteo-password".path;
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
