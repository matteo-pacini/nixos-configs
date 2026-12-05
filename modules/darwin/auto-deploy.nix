{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.custom.autoDeploy;
  cominDeploy = import ../shared/comin-deploy.nix {
    inherit pkgs;
    comin = config.services.comin.package;
    branchOperation = "switch";
    modeFile = "/var/lib/comin-deploy/mode";
  };
in
{
  imports = [ inputs.comin.darwinModules.comin ];

  options.custom.autoDeploy = {
    enable = lib.mkEnableOption "comin pull deployments of the CI-gated `deploy` branch";
    confirm = lib.mkEnableOption "confirmed deployments: comin fetches and builds each new commit, then waits. `comin-deploy` (also run by the desk's fleet panel) releases it with switch, or sets a mode that does so on its own";
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        services.comin = {
          enable = true;
          # nix-darwin no longer builds `activate-user`, which comin still runs
          # unconditionally, so every Darwin deployment fails before `activate`.
          # WAIT-FOR merged: https://github.com/nlewo/comin/pull/239
          #
          # comin sets only its own profile, but nix-darwin's activate-system
          # daemon points /etc and /run/current-system at the system in
          # /nix/var/nix/profiles/system. It runs at boot and whenever
          # activation reloads it: when its launchd plist differs, activation
          # unloads it and runs `launchctl load -w`, which starts a RunAtLoad
          # job. Patch 002 makes comin set that profile before `activate` for a
          # switch or boot deployment, so neither a boot nor such a reload puts
          # back the system of the last darwin-rebuild.
          # WAIT-FOR merged: https://github.com/nlewo/comin/pull/232
          package = inputs.comin.packages.${pkgs.stdenv.hostPlatform.system}.comin.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [
              ../../patches/comin/001-darwin-activate-user-optional.patch
              ../../patches/comin/002-darwin-set-system-profile.patch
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
          # nix-darwin leaves networking.hostName unset; comin needs the
          # darwinConfigurations name.
          hostname = config.custom.host.name;
        };

        # comin runs `activate` in comin's own process group, and activation unloads
        # comin whenever its plist changes (any nixpkgs bump). launchd then kills
        # the whole group, so activation dies before the new plist is loaded and
        # comin stays down. Abandoning the group lets activation finish and reload it.
        launchd.daemons.comin.serviceConfig.AbandonProcessGroup = true;
      }
      (lib.mkIf cfg.confirm {
        environment.systemPackages = [ cominDeploy ];
        # admin writes the mode file, through comin-deploy (by hand or from the desk's fleet panel).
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
    ]
  );
}
