# Homebrew through nix-homebrew, owned by the host's main user, with taps
# pinned to the flake's homebrew-core and homebrew-cask inputs.
{ inputs, lib, ... }:
{
  flake.modules.darwin.homebrew = lib.mkMerge [
    inputs.nix-homebrew.darwinModules.nix-homebrew
    (
      { config, ... }:
      {
        nix-homebrew = {
          enable = true;
          inherit (config.custom.host) user;
          taps = {
            "homebrew/homebrew-core" = inputs.homebrew-core;
            "homebrew/homebrew-cask" = inputs.homebrew-cask;
          };
          mutableTaps = false;
        };
      }
    )
  ];
}
