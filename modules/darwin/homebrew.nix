# Homebrew through nix-homebrew, with taps pinned to the flake's
# homebrew-core and homebrew-cask inputs. Hosts set nix-homebrew.user.
{ inputs, lib, ... }:
{
  flake.modules.darwin.homebrew = lib.mkMerge [
    inputs.nix-homebrew.darwinModules.nix-homebrew
    {
      nix-homebrew = {
        enable = true;
        taps = {
          "homebrew/homebrew-core" = inputs.homebrew-core;
          "homebrew/homebrew-cask" = inputs.homebrew-cask;
        };
        mutableTaps = false;
      };
    }
  ];
}
