{ lib, modulesFor, ... }:
{
  hosts.CauldronLake = {
    system = "x86_64-linux";
    features = [
      "overlays"
      "custom"
      "ssh-mesh"
      "CauldronLake"
      "CauldronLake-wiring"
      "agenix"
      "home-manager"
    ];
  };

  flake.modules.nixos.CauldronLake =
    {
      config,
      inputs,
      ...
    }:
    {
      imports = [
        ./hardware.nix
        ./networking.nix
        ./users.nix
        ./desktop.nix
        ./audio.nix
        ./services.nix
        ./gaming.nix
        ./printer.nix
        ./iphone.nix
      ];

      custom.kernel.enable = true;
      custom.bluetooth.enable = true;
      custom.fonts.enable = true;
      custom.nix-index.enable = true;

      custom.nix-core = {
        enable = true;
        trustedUsers = [
          "debora"
          "root"
        ];
      };

      custom.locale = {
        enable = true;
        consoleKeyMap = "uk";
      };

      custom.autoDeploy = {
        enable = true;
      };
      # comin's own user service; notifies when a staged deployment needs a reboot.
      services.comin.desktop.enable = true;

      system.stateVersion = "26.05";
    };

  # The host's overlay and Home Manager users.
  flake.modules.nixos.CauldronLake-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/cauldronlake.nix) ];
    home-manager.users.debora = lib.mkMerge (
      modulesFor "homeManager" [
        "firefox"
        "dracula"
        "zsh"
        "shell-tools"
        "starship"
        "release-check"
      ]
      ++ [ (import ./users/debora) ]
    );
    home-manager.users.matteo = lib.mkMerge (
      modulesFor "homeManager" [
        "zsh"
        "starship"
        "release-check"
      ]
      ++ [ (import ./users/matteo) ]
    );
  };
}
