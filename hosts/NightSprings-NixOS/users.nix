{ pkgs, ... }:
{
  programs.zsh.enable = true;

  # Aurora's first boot writes this to owner.nix once it has rekeyed the
  # disk; the first-sign-in unlock hooks are inert after that.
  aurora.firstboot.passwordHooks = false;

  users.users."matteo" = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
      "audio"
      "video"
      "input"
      "gamemode"
    ];
    shell = pkgs.zsh;
    # Written by Aurora's first boot; keeps the hash out of the Nix store.
    hashedPasswordFile = "/var/lib/aurora/owner-password.hash";
  };
}
