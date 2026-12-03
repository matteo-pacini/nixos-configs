# The part of custom.nix-core the NixOS and nix-darwin modules share: the
# trusted users, GC retention, the attic cache, substitution fallback, flakes,
# the nixpkgs registry entry and allowUnfree. modules/{nixos,darwin}/nix-core.nix
# declare custom.nix-core.enable and add the platform's scheduling, builders
# and nix-path.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.custom.nix-core;
in
{
  options.custom.nix-core = {
    nixpkgs = lib.mkOption {
      type = lib.types.raw;
      default = inputs.nixpkgs;
      defaultText = lib.literalExpression "inputs.nixpkgs";
      description = "The nixpkgs flake that the nixpkgs registry entry and nix-path point at.";
    };
    gc.deleteOlderThan = lib.mkOption {
      type = lib.types.str;
      default = "30d";
      description = "Age passed to nix-collect-garbage --delete-older-than.";
    };
    trustedUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "root" ];
      description = "List of trusted Nix users";
    };
    atticCache = {
      enable = lib.mkEnableOption "the self-hosted attic cache as a system-level substituter";
      netrcFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "netrc file with the attic token, for pulling from the private cache";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        nix = {
          registry = {
            nixpkgs.flake = cfg.nixpkgs;
          };
          settings = {
            experimental-features = [
              "nix-command"
              "flakes"
            ];
            trusted-users = cfg.trustedUsers;
            # When the attic cache refuses the token or is down, build from source instead of failing comin and rebuilds.
            fallback = true;
          };
        };
        nixpkgs.config.allowUnfree = true;
      }
      # System-level so the substituter applies to every user (the
      # nix-daemon performs all downloads), with no flake nixConfig
      # trust prompts
      (lib.mkIf cfg.atticCache.enable {
        nix.settings = {
          extra-substituters = [ "https://cache.matteopacini.me/main" ];
          extra-trusted-public-keys = [ "main:qAfi80bao6jxVrLVIuX07sthJscb2CcFBboYsEBxdG4=" ];
        }
        // lib.optionalAttrs (cfg.atticCache.netrcFile != null) {
          netrc-file = cfg.atticCache.netrcFile;
        };

        environment.systemPackages = lib.optionals (cfg.atticCache.netrcFile != null) [
          (import ./attic-push-closure.nix {
            inherit pkgs;
            inherit (cfg.atticCache) netrcFile;
          })
          (import ./attic-cli.nix {
            inherit pkgs;
            inherit (cfg.atticCache) netrcFile;
          })
        ];
      })
    ]
  );
}
