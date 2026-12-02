# comin pull deployments of the CI-gated `deploy` branch
# (docs/auto-deploy-handbook.md).
{
  flake.modules.nixos.auto-deploy =
    {
      config,
      lib,
      pkgs,
      inputs,
      ...
    }:
    let
      cfg = config.custom.autoDeploy;
      cominDeploy = import ./_shared/comin-deploy.nix {
        inherit pkgs;
        comin = config.services.comin.package;
        branchOperation = "boot";
        modeFile = "/var/lib/comin-deploy/mode";
      };
    in
    {
      imports = [ inputs.comin.nixosModules.comin ];

      options.custom.autoDeploy = {
        confirm = lib.mkEnableOption "confirmed deployments: comin fetches and builds each new commit, then waits. `comin-deploy` (and the herdr Deploy panel's host menu) releases it with boot or switch, or sets a mode that does so on its own";
        poll = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether comin polls the remote every 60 seconds. When false it fetches, and so evaluates and builds, only on `comin fetch`.";
        };
      };

      config = lib.mkMerge [
        {
          services.comin = {
            enable = true;
            # Prometheus metrics; nothing scrapes them yet, so keep them off the LAN.
            exporter.listen_address = "127.0.0.1";
            remotes = [
              (
                {
                  name = "origin";
                  url = "https://github.com/matteo-pacini/nixos-configs.git";
                  branches.main = {
                    name = "deploy";
                    operation = "boot";
                  };
                }
                # comin starts no poll job for a remote whose period is 0
                # (internal/scheduler/scheduler.go in comin v0.14).
                // lib.optionalAttrs (!cfg.poll) { poller.period = 0; }
              )
            ];
            deployConfirmer.mode = if cfg.confirm then "manual" else "without";
          };
        }
        (lib.mkIf cfg.confirm {
          environment.systemPackages = [ cominDeploy ];
          # wheel writes the mode file, through comin-deploy or the herdr panel.
          systemd.tmpfiles.rules = [ "d /var/lib/comin-deploy 0775 root wheel -" ];
          systemd.services.comin-deploy-auto = {
            description = "Deploy the generation comin is holding, if the comin-deploy mode says so";
            after = [ "comin.service" ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${cominDeploy}/bin/comin-deploy auto";
            };
          };
          systemd.timers.comin-deploy-auto = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "2min";
              OnUnitActiveSec = "1min";
            };
          };
        })
      ];
    };

  flake.modules.darwin.auto-deploy =
    {
      config,
      lib,
      pkgs,
      inputs,
      ...
    }:
    let
      cfg = config.custom.autoDeploy;
      cominDeploy = import ./_shared/comin-deploy.nix {
        inherit pkgs;
        comin = config.services.comin.package;
        branchOperation = "switch";
        modeFile = "/var/lib/comin-deploy/mode";
      };
    in
    {
      imports = [ inputs.comin.darwinModules.comin ];

      options.custom.autoDeploy = {
        confirm = lib.mkEnableOption "confirmed deployments: comin fetches and builds each new commit, then waits. `comin-deploy` (and the herdr Deploy panel's host menu) releases it with switch, or sets a mode that does so on its own";
      };

      config = lib.mkMerge [
        {
          services.comin = {
            enable = true;
            # networking.hostName is unset on the Macs; comin picks
            # darwinConfigurations.<hostname>.
            hostname = config.custom.host.name;
            # nix-darwin no longer builds `activate-user`, which comin still runs
            # unconditionally, so every Darwin deployment fails before `activate`.
            # WAIT-FOR merged: https://github.com/nlewo/comin/pull/239
            package = inputs.comin.packages.${pkgs.stdenv.hostPlatform.system}.comin.overrideAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                ../patches/comin/001-darwin-activate-user-optional.patch
              ];
            });
            # Prometheus metrics; nothing scrapes them yet, so keep them off the LAN.
            exporter.listen_address = "127.0.0.1";
            remotes = [
              {
                name = "origin";
                url = "https://github.com/matteo-pacini/nixos-configs.git";
                branches.main.name = "deploy";
              }
            ];
            deployConfirmer.mode = if cfg.confirm then "manual" else "without";
          };

          # comin runs `activate` in comin's own process group, and activation unloads
          # comin whenever its plist changes (any nixpkgs bump). launchd then kills
          # the whole group, so activation dies before the new plist is loaded and
          # comin stays down. Abandoning the group lets activation finish and reload it.
          launchd.daemons.comin.serviceConfig.AbandonProcessGroup = true;
        }
        (lib.mkIf cfg.confirm {
          environment.systemPackages = [ cominDeploy ];
          # admin writes the mode file, through comin-deploy or the herdr panel.
          system.activationScripts.postActivation.text = ''
            mkdir -p /var/lib/comin-deploy
            chgrp admin /var/lib/comin-deploy
            chmod 0775 /var/lib/comin-deploy
          '';
          launchd.daemons.comin-deploy-auto = {
            command = "${cominDeploy}/bin/comin-deploy auto";
            serviceConfig = {
              StartInterval = 60;
              StandardOutPath = "/var/log/comin-deploy.log";
              StandardErrorPath = "/var/log/comin-deploy.log";
            };
          };
        })
      ];
    };
}
