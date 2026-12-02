{ inputs, lib, ... }:
{
  hosts.BrightFalls = {
    system = "x86_64-linux";
    features = [
      "overlays"
      "custom"
      "BrightFalls"
      "BrightFalls-wiring"
      "home-manager"
      "BrightFalls-disko"
      "agenix"
    ];
  };

  flake.modules.nixos.BrightFalls =
    {
      config,
      pkgs,
      ...
    }:
    {
      imports = [
        ./networking.nix
        ./users.nix
        ./desktop-hyprland.nix
        ./audio
        ./services.nix
        ./graphics.nix
        ./gaming.nix
        ./hardware.nix
        ./boot-splash.nix
        ./printer.nix
        ./virtualization.nix
      ];

      custom.kernel.enable = true;

      custom.nix-core = {
        enable = true;
        # Offload per command: nom build --builders @/etc/nix/machines -j0 ...
        nexusBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        nightspringsBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        nightspringsNixosBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        trustedUsers = [
          "matteo"
          "root"
        ];
        atticCache = {
          enable = true;
          netrcFile = config.age.secrets."brightfalls/attic-netrc".path;
        };
      };

      boot.loader.systemd-boot = {
        enable = true;
        editor = false; # no console kernel-cmdline editing
        memtest86.enable = pkgs.stdenv.hostPlatform.isx86;
        configurationLimit = 5;
      };
      boot.loader.efi.canTouchEfiVariables = true;
      boot.loader.timeout = 30;
      # /tmp is on the root disk, not tmpfs; tmpfiles' 10d age rule alone lets it grow to 20G+.
      boot.tmp.cleanOnBoot = true;

      environment.systemPackages = with pkgs; [
        sshfs
      ];

      # Force-installs the Claude in Chrome extension into Chromium. Chromium
      # reads managed policy only from compiled-in /etc paths, so this cannot
      # live next to custom.claude-code.chrome.enable in Home Manager.
      programs.chromium = {
        enable = true;
        extensions = [ "fcoeoabgfenejglbffodgkkbkcdhcgfn" ];
      };

      custom.locale.enable = true;
      custom.bluetooth.enable = true;
      custom.fonts.enable = true;
      custom.nix-index.enable = true;

      custom.autoDeploy = {
        enable = true;
        confirm = true;
      };
      # comin's own user service; notifies when a staged deployment needs a reboot.
      services.comin.desktop.enable = true;
      # `comin desktop` panics unless its first notification is delivered, and
      # it starts alongside the shell, which may not own the notification name
      # yet. It also exits 1 whenever comin's event stream drops (comin restarts
      # itself after deploying its own unit); each restart notifies once, so the
      # start limit caps that at six in two minutes.
      # Ordered after graphical-session.target, not before it like the target's
      # other wanted units: the shell starts after the target, so waiting here
      # for its notification name before the target would stall the session.
      systemd.user.services.comin-desktop = {
        after = [ "graphical-session.target" ];
        startLimitIntervalSec = 120;
        startLimitBurst = 6;
        serviceConfig = {
          ExecStartPre = "${pkgs.glib.bin}/bin/gdbus wait --session --timeout 60 org.freedesktop.Notifications";
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };

      system.stateVersion = "26.05";
    };

  # The host's overlay, Home Manager user and secrets.
  flake.modules.nixos.BrightFalls-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/brightfalls.nix) ];
    home-manager.backupFileExtension = "backup";
    home-manager.users.matteo = import ./users/matteo;
    age.secrets."brightfalls/attic-netrc".file = ../../secrets/brightfalls/attic-netrc.age;
    age.secrets."openrouter.env" = {
      file = ../../secrets/shared/openrouter.env.age;
      owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
    };
    # Read by the calendar-sync user service and the Quickshell panel.
    age.secrets."shared/caldav-url" = {
      file = ../../secrets/shared/caldav-url.age;
      owner = "matteo";
    };
    age.secrets."shared/caldav-user" = {
      file = ../../secrets/shared/caldav-user.age;
      owner = "matteo";
    };
    age.secrets."shared/caldav-password" = {
      file = ../../secrets/shared/caldav-password.age;
      owner = "matteo";
    };
    # Read by desk-mqtt, which the Quickshell office panel runs.
    age.secrets."brightfalls/office-mqtt" = {
      file = ../../secrets/brightfalls/office-mqtt.age;
      owner = "matteo";
    };
    # Read by desk-weather, which the Quickshell weather panel runs.
    age.secrets."shared/weather" = {
      file = ../../secrets/shared/weather.age;
      owner = "matteo";
    };
  };

  flake.modules.nixos.BrightFalls-disko = lib.mkMerge [
    inputs.disko.nixosModules.disko
    ./disko.nix
  ];
}
