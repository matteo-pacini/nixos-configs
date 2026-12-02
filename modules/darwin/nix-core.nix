{
  flake.modules.darwin.nix-core =
    {
      config,
      lib,
      pkgs,
      inputs,
      ...
    }:
    let
      cfg = config.custom.nix-core;

      atticPushClosure = import ../_shared/attic-push-closure.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };

      atticCli = import ../_shared/attic-cli.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };
    in
    {
      options.custom.nix-core = {
        enable = lib.mkEnableOption "Shared Nix and Nixpkgs configuration for Darwin hosts";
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
        nexusBuilder.enable = lib.mkEnableOption ''
          Nexus as a remote builder over the SSH mesh, for x86_64-linux builds,
          using the primary user's ~/.ssh/mesh key'';
        nightspringsNixosBuilder.enable = lib.mkEnableOption ''
          NightSprings-NixOS as a remote builder over the SSH mesh, for
          aarch64-linux builds, using the primary user's ~/.ssh/mesh key'';
      };

      config = lib.mkIf cfg.enable (
        lib.mkMerge [
          {
            nix = {
              nixPath = [ "nixpkgs=${inputs.nixpkgs}" ];
              registry = {
                nixpkgs.flake = inputs.nixpkgs;
              };
              extraOptions = ''
                extra-platforms = x86_64-darwin aarch64-darwin
              '';
              settings = {
                experimental-features = [
                  "nix-command"
                  "flakes"
                ];
                trusted-users = cfg.trustedUsers;
                sandbox = "relaxed";
              };
            };
            nixpkgs.config.allowUnfree = true;
          }
          {
            # Scheduled GC + store optimisation via launchd. Darwin has no
            # dates/persistent/randomizedDelaySec (removed options); launchd
            # coalesces a missed calendar job and fires it once on next wake.
            nix.gc = {
              automatic = true;
              interval = lib.mkDefault [
                {
                  Weekday = 7;
                  Hour = 4;
                  Minute = 0;
                }
              ];
              options = "--delete-older-than ${cfg.gc.deleteOlderThan}";
            };
            nix.optimise = {
              automatic = true;
              interval = lib.mkDefault [
                {
                  Weekday = 7;
                  Hour = 5;
                  Minute = 0;
                }
              ];
            };
          }
          # Darwin derivations never match the builder's systems, so they stay
          # local; only Linux builds are offloaded.
          (lib.mkIf cfg.nexusBuilder.enable {
            nix.buildMachines = [
              (import ../_shared/nexus-builder.nix {
                sshKey = "${config.system.primaryUserHome}/.ssh/mesh";
                lanOnly = (import ../../lib/ssh-mesh.nix).hosts.${config.custom.sshMesh.host}.lanOnly or false;
              })
            ];
            nix.distributedBuilds = true;
            nix.settings.builders-use-substitutes = true;
          })
          (lib.mkIf cfg.nightspringsNixosBuilder.enable {
            nix.buildMachines = [
              (import ../_shared/nightsprings-nixos-builder.nix {
                sshKey = "${config.system.primaryUserHome}/.ssh/mesh";
                lanOnly = (import ../../lib/ssh-mesh.nix).hosts.${config.custom.sshMesh.host}.lanOnly or false;
              })
            ];
            nix.distributedBuilds = true;
            nix.settings.builders-use-substitutes = true;
          })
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
              atticPushClosure
              atticCli
            ];
          })
        ]
      );
    };
}
