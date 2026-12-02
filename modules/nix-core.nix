{
  flake.modules.nixos.nix-core =
    {
      config,
      lib,
      pkgs,
      inputs,
      ...
    }:
    let
      cfg = config.custom.nix-core;

      atticPushClosure = import ./_shared/attic-push-closure.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };

      atticCli = import ./_shared/attic-cli.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };

      nightspringsBuilder = import ./_shared/nightsprings-builder.nix {
        inherit (cfg.nightspringsBuilder) sshKey;
      };

      nightspringsNixosBuilder = import ./_shared/nightsprings-nixos-builder.nix {
        inherit (cfg.nightspringsNixosBuilder) sshKey;
      };

      # The builders used without --builders while distributedBuilds is off:
      # each builds only systems this host does not build natively. Nexus is
      # left out, as it would take x86_64-linux builds too.
      defaultBuilders =
        lib.optional cfg.nightspringsBuilder.enable nightspringsBuilder
        ++ lib.optional cfg.nightspringsNixosBuilder.enable nightspringsNixosBuilder;
      builderSpec =
        m:
        lib.concatStringsSep " " [
          "${m.protocol}://${m.sshUser}@${m.hostName}"
          (lib.concatStringsSep "," m.systems)
          m.sshKey
          (toString m.maxJobs)
          (toString m.speedFactor)
          (lib.concatStringsSep "," m.supportedFeatures)
        ];
    in
    {
      options.custom.nix-core = {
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
        extraPlatforms = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra platforms for cross-compilation support";
        };
        permittedInsecurePackages = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "List of insecure packages to permit";
        };
        atticCache = {
          enable = lib.mkEnableOption "the self-hosted attic cache as a system-level substituter";
          netrcFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "netrc file with the attic token, for pulling from the private cache";
          };
        };
        nexusBuilder = {
          enable = lib.mkEnableOption "Nexus as a remote builder over the SSH mesh (/etc/nix/machines)";
          sshKey = lib.mkOption {
            type = lib.types.str;
            description = "Absolute path to the user's SSH mesh key, e.g. /home/matteo/.ssh/mesh.";
          };
          automatic = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Offload builds to Nexus by default (nix.distributedBuilds). When
              false, offload per command with
              `--builders @/etc/nix/machines -j0`.
            '';
          };
        };
        nightspringsBuilder = {
          enable = lib.mkEnableOption "NightSprings as an aarch64-darwin remote builder over the SSH mesh (/etc/nix/machines)";
          sshKey = lib.mkOption {
            type = lib.types.str;
            description = ''
              Absolute path to the user's SSH mesh key, e.g. /home/matteo/.ssh/mesh.
              aarch64-darwin builds always go to NightSprings; the other
              machines in /etc/nix/machines stay per command unless
              nexusBuilder.automatic is set.
            '';
          };
        };
        nightspringsNixosBuilder = {
          enable = lib.mkEnableOption "NightSprings-NixOS as a native aarch64-linux remote builder over the SSH mesh (/etc/nix/machines)";
          sshKey = lib.mkOption {
            type = lib.types.str;
            description = ''
              Absolute path to the user's SSH mesh key, e.g. /home/matteo/.ssh/mesh.
              aarch64-linux builds always go to NightSprings-NixOS while it is
              reachable; the other machines in /etc/nix/machines stay per
              command unless nexusBuilder.automatic is set.
            '';
          };
        };
      };

      config = lib.mkMerge [
        {
          nix = {
            registry = {
              nixpkgs.flake = inputs.nixpkgs;
            };
            settings = {
              nix-path = [ "nixpkgs=${inputs.nixpkgs}" ];
              experimental-features = [
                "nix-command"
                "flakes"
              ];
              trusted-users = cfg.trustedUsers;
            };
          };
          nixpkgs.config.allowUnfree = true;
        }
        {
          # Scheduled garbage collection + store optimisation. persistent so
          # intermittent hosts catch up a missed timer on next boot; jitter
          # softens the post-boot I/O spike. Hosts override dates/retention.
          nix.gc = {
            automatic = true;
            dates = lib.mkDefault "Sun 04:00";
            options = "--delete-older-than ${cfg.gc.deleteOlderThan}";
            persistent = true;
            randomizedDelaySec = "30min";
          };
          nix.optimise = {
            automatic = true;
            dates = lib.mkDefault [ "Sun 05:00" ];
            randomizedDelaySec = "30min";
          };
        }
        (lib.mkIf cfg.nexusBuilder.enable {
          nix.buildMachines = [
            (import ./_shared/nexus-builder.nix { inherit (cfg.nexusBuilder) sshKey; })
          ];
          nix.distributedBuilds = cfg.nexusBuilder.automatic;
          nix.settings.builders-use-substitutes = true;
        })
        (lib.mkIf cfg.nightspringsBuilder.enable {
          nix.buildMachines = [ nightspringsBuilder ];
        })
        (lib.mkIf cfg.nightspringsNixosBuilder.enable {
          nix.buildMachines = [ nightspringsNixosBuilder ];
        })
        (lib.mkIf (defaultBuilders != [ ]) {
          # distributedBuilds would also offload to every other machine in
          # /etc/nix/machines (Nexus), so name only the default builders.
          # With distributedBuilds on, @/etc/nix/machines covers them.
          nix.settings.builders = lib.mkIf (!config.nix.distributedBuilds) (
            lib.mkForce (lib.concatMapStringsSep " ; " builderSpec defaultBuilders)
          );
          nix.settings.builders-use-substitutes = true;
        })
        (lib.mkIf (cfg.extraPlatforms != [ ]) {
          nix.settings.extra-platforms = cfg.extraPlatforms;
        })
        (lib.mkIf (cfg.permittedInsecurePackages != [ ]) {
          nixpkgs.config.permittedInsecurePackages = cfg.permittedInsecurePackages;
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
      ];
    };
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

      atticPushClosure = import ./_shared/attic-push-closure.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };

      atticCli = import ./_shared/attic-cli.nix {
        inherit pkgs;
        netrcFile = cfg.atticCache.netrcFile;
      };
    in
    {
      options.custom.nix-core = {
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

      config = lib.mkMerge [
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
            (import ./_shared/nexus-builder.nix {
              sshKey = "${config.system.primaryUserHome}/.ssh/mesh";
              lanOnly = (import ../lib/ssh-mesh.nix).hosts.${config.custom.host.name}.lanOnly or false;
            })
          ];
          nix.distributedBuilds = true;
          nix.settings.builders-use-substitutes = true;
        })
        (lib.mkIf cfg.nightspringsNixosBuilder.enable {
          nix.buildMachines = [
            (import ./_shared/nightsprings-nixos-builder.nix {
              sshKey = "${config.system.primaryUserHome}/.ssh/mesh";
              lanOnly = (import ../lib/ssh-mesh.nix).hosts.${config.custom.host.name}.lanOnly or false;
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
      ];
    };
}
