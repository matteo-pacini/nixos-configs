{ lib, modulesFor, ... }:
{
  hosts.Nexus = {
    system = "x86_64-linux";
    features = [
      "overlays"
      "custom"
      "ssh-mesh"
      "Nexus"
      "Nexus-wiring"
      "home-manager"
      "agenix"
      "openrouter"
    ];
  };

  flake.modules.nixos.Nexus =
    {
      config,
      pkgs,
      inputs,
      ...
    }:
    {
      imports = [
        ./networking.nix
        ./users.nix
        ./gpu.nix
        ./hardware.nix
        ./hardware-extra.nix
        ./services
        ./snapraid.nix
        ./mdadm.nix
        ./storage-tuning.nix
        ./hd-idle.nix
        ./disk-burnin.nix
        ./fans
      ];

      custom.kernel.enable = true;
      custom.nix-index.enable = true;

      custom.autoDeploy = {
        enable = true;
        confirm = true;
      };

      custom.nix-core = {
        enable = true;
        nightspringsBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        nightspringsNixosBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        trustedUsers = [
          "root"
          "matteo"
        ];
        extraPlatforms = [ "x86_64-linux" ];
      };

      boot.loader.grub = {
        enable = true;
        efiSupport = false;
        # First SSD
        device = "/dev/disk/by-id/ata-CT2000MX500SSD1_2308E6B0D773";
        memtest86.enable = true;
        configurationLimit = 5;
      };

      # Headless host that only ever sees remote terminals: install every
      # terminal's terminfo so ssh sessions (xterm-ghostty et al.) resolve TERM.
      environment.enableAllTerminfo = true;

      environment.systemPackages = with pkgs; [
        terminus_font
        mergerfs
        mergerfs-tools
        snapraid
        htop
        nix-output-monitor
        screen
      ];

      console.packages = [ pkgs.terminus_font ];

      custom.locale = {
        enable = true;
        consoleFont = "ter-v24n";
      };

      system.stateVersion = "26.05";
    };

  # The host's overlay, Home Manager user and secrets.
  flake.modules.nixos.Nexus-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/nexus.nix) ];
    home-manager.users.matteo = lib.mkMerge (
      modulesFor "homeManager" [
        "dracula"
        "git"
        "atuin"
        "zsh"
        "shell-tools"
        "nvf"
        "starship"
        "claude-code"
        "codex"
        "opencode"
        "release-check"
      ]
      ++ [ (import ./users/matteo) ]
    );
    age.secrets."nexus/disk0".file = ../../secrets/nexus/disk0.age;
    age.secrets."nexus/disk1".file = ../../secrets/nexus/disk1.age;
    age.secrets."nexus/disk2".file = ../../secrets/nexus/disk2.age;
    age.secrets."nexus/disk3".file = ../../secrets/nexus/disk3.age;
    age.secrets."nexus/disk4".file = ../../secrets/nexus/disk4.age;
    age.secrets."nexus/disk5".file = ../../secrets/nexus/disk5.age;
    age.secrets."nexus/disk6".file = ../../secrets/nexus/disk6.age;
    age.secrets."nexus/disk7".file = ../../secrets/nexus/disk7.age;
    age.secrets."nexus/disk8".file = ../../secrets/nexus/disk8.age;
    age.secrets."nexus/disk9".file = ../../secrets/nexus/disk9.age;
    age.secrets."nexus/attic-env".file = ../../secrets/nexus/attic-env.age;
    age.secrets."nexus/attic-netrc".file = ../../secrets/nexus/attic-netrc.age;
    age.secrets."nexus/janitor.env".file = ../../secrets/nexus/janitor.env.age;
    age.secrets."nexus/restic-env".file = ../../secrets/nexus/restic-env.age;
    age.secrets."nexus/restic-password".file = ../../secrets/nexus/restic-password.age;
    age.secrets."nexus/route53-env".file = ../../secrets/nexus/route53-env.age;
    age.secrets."nexus/fuel-finder".file = ../../secrets/nexus/fuel-finder.age;
    age.secrets."nexus/fuel-finder-station".file = ../../secrets/nexus/fuel-finder-station.age;
    age.secrets."nexus/fpnas-sync-key" = {
      file = ../../secrets/nexus/fpnas-sync-key.age;
      owner = "fabrizio"; # fpnas-sync runs as fabrizio so pulled files get its ownership
      mode = "400";
    };

    age.secrets."nexus/grafana-admin-password" = {
      file = ../../secrets/nexus/grafana-admin-password.age;
      owner = "grafana";
      group = "grafana";
      mode = "770";
    };
    age.secrets."nexus/grafana-secret-key" = {
      file = ../../secrets/nexus/grafana-secret-key.age;
      owner = "grafana";
      group = "grafana";
      mode = "770";
    };

    age.secrets."nexus/zigbee2mqtt.env" = {
      file = ../../secrets/nexus/zigbee2mqtt.env.age;
      owner = "zigbee2mqtt";
      group = "zigbee2mqtt";
      mode = "770";
    };
    age.secrets."nexus/n8n-env".file = ../../secrets/nexus/n8n-env.age;
    age.secrets."nexus/ssh-mesh-ca" = {
      file = ../../secrets/nexus/ssh-mesh-ca.age;
      owner = "sshca";
      group = "sshca";
      mode = "400";
    };
  };
}
