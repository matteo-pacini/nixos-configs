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
    branchOperation = "boot";
    modeFile = "/var/lib/comin-deploy/mode";
  };
in
{
  imports = [ inputs.comin.nixosModules.comin ];

  options.custom.autoDeploy = {
    enable = lib.mkEnableOption "comin pull deployments of the CI-gated `deploy` branch, staged with switch-to-configuration boot";
    confirm = lib.mkEnableOption "confirmed deployments: comin fetches and builds each new commit, then waits. `comin-deploy` (also run by the desk's fleet panel) releases it with boot or switch, or sets a mode that does so on its own";
    poll = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether comin polls the remote every 60 seconds (see `pollWhile` to narrow it). When false it fetches, and so evaluates and builds, only on `comin fetch`.";
    };
    pollWhile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "power-ac.service";
      description = "A systemd unit. When set, comin's own poller is off and `comin-poll.timer` runs `comin fetch` every 60 seconds, first right after it starts, only while this unit is active. `comin fetch` by hand works either way. A fetch, evaluation or build already running when the unit stops is left to finish.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.pollWhile == null || cfg.poll;
            message = "custom.autoDeploy.pollWhile narrows polling; it contradicts poll = false.";
          }
        ];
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
              // lib.optionalAttrs (!cfg.poll || cfg.pollWhile != null) { poller.period = 0; }
            )
          ];
          deployConfirmer.mode = if cfg.confirm then "manual" else "without";
        };
      }
      (lib.mkIf cfg.confirm {
        environment.systemPackages = [ cominDeploy ];
        # wheel writes the mode file, through comin-deploy (by hand or from the desk's fleet panel).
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
      # comin's poller cannot be paused at runtime (it is set up once at
      # startup, and `comin suspend` stops builds and deploys, not fetches), so
      # a timer that follows the unit does the polling instead.
      (lib.mkIf (cfg.pollWhile != null) {
        systemd.services.comin-poll = {
          description = "Have comin fetch its remotes";
          # A tick before comin's socket is up fails; the next one retries.
          after = [ "comin.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${config.services.comin.package}/bin/comin fetch";
          };
        };
        systemd.timers.comin-poll = {
          description = "Have comin fetch its remotes while ${cfg.pollWhile} is active";
          # timers.target too: a switch only re-starts active targets, so a
          # switch that adds this timer while the unit already runs would
          # otherwise leave it stopped until the unit next starts. Requisite
          # keeps that pull from starting the timer while the unit is inactive.
          wantedBy = [
            cfg.pollWhile
            "timers.target"
          ];
          requisite = [ cfg.pollWhile ];
          after = [ cfg.pollWhile ];
          partOf = [ cfg.pollWhile ];
          timerConfig = {
            OnActiveSec = "0";
            OnUnitActiveSec = "1min";
          };
        };
      })
    ]
  );
}
