# Built on Aurora's own nixpkgs, not this flake's: Aurora's binary cache
# holds the kernel, Mesa and the other packages its overlay replaces.
{ inputs, lib, ... }:
{
  hosts.NightSprings-NixOS = {
    system = "aarch64-linux";
    builder = inputs.aurora.inputs.nixpkgs.lib.nixosSystem;
    features = [
      "aurora"
      "overlays"
      "custom"
      "NightSprings-NixOS"
      "NightSprings-NixOS-wiring"
      "home-manager-aurora"
      "agenix"
    ];
  };

  flake.modules.nixos.NightSprings-NixOS =
    {
      config,
      inputs,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [
        ./hardware.nix
        ./users.nix
        ./desktop.nix
        ./audio.nix
        ./power.nix
        ./gaming.nix
        ./kvm-raw.nix
      ];

      aurora.desktop = "minimal";

      # Aurora's boot-splash.nix guards only plymouth-start's preStart with
      # boot.plymouth.enable, so with Plymouth off it still declares the unit,
      # which systemd refuses for having no ExecStart. Nothing requires it.
      # WAIT-FOR manual: none (checked 2026-11-30)
      systemd.services.plymouth-start.enable = lib.mkIf (!config.boot.plymouth.enable) false;
      boot.initrd.systemd.services.plymouth-start.enable = lib.mkIf (!config.boot.plymouth.enable) false;

      custom.bluetooth.enable = true;
      custom.fonts.enable = true;
      custom.nix-index.enable = true;

      custom.nix-core = {
        enable = true;
        nexusBuilder = {
          enable = true;
          sshKey = "/home/matteo/.ssh/mesh";
        };
        trustedUsers = [
          "root"
          "matteo"
        ];
        atticCache = {
          enable = true;
          netrcFile = config.age.secrets."nightsprings-nixos/attic-netrc".path;
        };
      };

      # custom.nix-core points these at this flake's nixpkgs; this host's
      # packages come from Aurora's.
      nix.registry.nixpkgs.flake = lib.mkForce inputs.aurora.inputs.nixpkgs;
      nix.settings.nix-path = lib.mkForce [ "nixpkgs=${inputs.aurora.inputs.nixpkgs}" ];

      custom.locale.enable = true;

      networking.hostName = "NightSprings-NixOS";

      networking.firewall = {
        enable = true;
        trustedInterfaces = [ "tailscale0" ];
      };

      # wpa_supplicant cannot do WPA3-SAE on the Broadcom Wi-Fi in Apple silicon Macs.
      networking.networkmanager.wifi.backend = "iwd";

      services.tailscale.enable = true;

      custom.sshMesh = {
        enable = true;
        host = "NightSprings-NixOS";
      };

      # The resolver Mullvad's module asks for (by mkDefault), and the one
      # tailscaled then sets MagicDNS through, on tailscale0 only, instead of
      # rewriting resolv.conf through resolvconf. NetworkManager follows it.
      services.resolved.enable = true;
      services.mullvad-vpn.enable = true;
      services.mullvad-vpn.gui.enable = true;

      # Polls nothing: comin fetches, builds and holds a commit only after
      # `comin fetch` here, and the desk's fleet panel releases it.
      custom.autoDeploy = {
        enable = true;
        confirm = true;
        poll = false;
      };

      # Aurora keeps sshd off at boot unless this is set.
      aurora.openssh.startAtBoot = true;

      services.openssh = {
        enable = true;
        openFirewall = true;
        settings = {
          PermitRootLogin = "no";
          PasswordAuthentication = false;
          # NixOS defaults this to true, which lets PAM prompt for a password.
          KbdInteractiveAuthentication = false;
        };
        ports = [ 1788 ];
      };

      # The lid stays closed at the desk, driving two external displays. With the
      # lid closed, nothing but the lid or the power button wakes this Mac from
      # sleep, and the external displays often fail to come back.
      services.logind.settings.Login = {
        HandleLidSwitch = "ignore";
        HandleLidSwitchExternalPower = "ignore";
        HandleLidSwitchDocked = "ignore";
        # Aurora maps it to suspend, which is refused below. With the lid closed,
        # the power button is the only shutdown that needs no SSH.
        HandlePowerKey = lib.mkForce "poweroff";
      };
      systemd.sleep.settings.Sleep = {
        AllowSuspend = "no";
        AllowHibernation = "no";
        AllowHybridSleep = "no";
        AllowSuspendThenHibernate = "no";
      };

      programs.mosh.enable = true;

      services.printing.enable = true;
      services.printing.drivers = [ pkgs.brlaser ];
      # Its D-Bus service and udev rules set up USB printers; the program is the
      # printer settings window.
      services.system-config-printer.enable = true;
      programs.system-config-printer.enable = true;
      # mDNS, for the driverless queues cups-browsed creates for network printers.
      services.avahi.enable = true;

      # Force-installs the Claude in Chrome extension into Chromium. Chromium
      # reads managed policy only from compiled-in /etc paths, so this cannot
      # live next to custom.claude-code.chrome.enable in Home Manager.
      programs.chromium = {
        enable = true;
        extensions = [ "fcoeoabgfenejglbffodgkkbkcdhcgfn" ];
      };

      boot.tmp.cleanOnBoot = true;

      environment.systemPackages = with pkgs; [
        nix-output-monitor
        sshfs
      ];

      system.stateVersion = "26.05";
    };

  # The host's Home Manager user and secrets.
  flake.modules.nixos.NightSprings-NixOS-wiring = {
    home-manager.backupFileExtension = "backup";
    home-manager.users.matteo = import ./users/matteo;
    age.secrets."nightsprings-nixos/attic-netrc".file =
      ../../secrets/nightsprings-nixos/attic-netrc.age;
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
    # Read by desk-weather, which the Quickshell weather panel runs.
    age.secrets."shared/weather" = {
      file = ../../secrets/shared/weather.age;
      owner = "matteo";
    };
  };

  # The module set of the flake the Aurora Installer writes to /etc/nixos.
  # Its overlays come before the shared ones.
  flake.modules.nixos.aurora = lib.mkMerge [
    inputs.aurora.inputs.apple-silicon.nixosModules.default
    inputs.aurora.nixosModules.default
    inputs.aurora.nixosModules.image
    inputs.aurora.nixosModules.installed
    {
      nixpkgs.overlays = [
        inputs.aurora.inputs.apple-silicon.overlays.default
        inputs.aurora.overlays.default
      ];
    }
  ];
}
