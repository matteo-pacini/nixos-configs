{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Bleeding-edge nixpkgs master, used only to source a handful of
    # fast-moving packages (claude-code, opencode, herdr) ahead of the
    # nixos-unstable pin. Injected via overlays/shared.nix. Bump with
    # `nix flake update nixpkgs-master`.
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nix-darwin.url = "github:lnl7/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    nur.url = "github:nix-community/NUR";
    nur.inputs.nixpkgs.follows = "nixpkgs";
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
    xcode-dracula-theme = {
      url = "github:dracula/xcode";
      flake = false;
    };
    sublime-dracula-theme = {
      url = "github:dracula/sublime";
      flake = false;
    };
    dracula-wallpaper = {
      url = "github:dracula/wallpaper";
      flake = false;
    };
    firefox-gnome-theme = {
      url = "github:rafaelmardojai/firefox-gnome-theme";
      flake = false;
    };
    mac-app-util.url = "github:hraban/mac-app-util";
    mac-app-util.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.cl-nix-lite.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.cl-nix-lite.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    nvf.url = "github:NotAShelf/nvf";
    nvf.inputs.nixpkgs.follows = "nixpkgs";
    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
    #########
    # comin #
    #########
    # Pinned to a release: a broken comin cannot deploy its own fix.
    comin.url = "github:nlewo/comin/v0.14.0";
    comin.inputs.nixpkgs.follows = "nixpkgs";
    # Only used by comin's formatter; following avoids a second nixpkgs in the lock.
    comin.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    hex.url = "github:anomalyco/hex/v3.5.2";
    # Must share the system's glibc: Mesa's Vulkan drivers load into Hex's
    # process, and an older glibc leaves it with no GPU adapter.
    hex.inputs.nixpkgs.follows = "nixpkgs";
    hex.inputs.home-manager.follows = "home-manager";
    # NightSprings (Aurora NixOS). No nixpkgs follows: the host is built on
    # Aurora's own pin, which its binary cache matches. Pinned to a
    # channel-testing commit so `nix flake update` leaves it alone: it carries
    # the boot chain, so bump it by hand after reading what changed.
    aurora.url = "github:aurora-silicon/nixos-aurora/fd6219cd121d77ac0e23dbfe52299d712df90dc1";
    # Home Manager for NightSprings-NixOS only, on Aurora's hand-pinned 26.11
    # nixpkgs. HM master will move to 27.05 and may then use what 26.11
    # lacks, so this is a master commit still at 26.11, pinned by rev: bump
    # it by hand with `aurora`, and track release-26.11 once HM cuts it.
    # WAIT-FOR closed: nix-community/home-manager#10232
    home-manager-aurora.url = "github:nix-community/home-manager/5f5abf5eb8de62d954232f3797b5bf4505656b91";
    home-manager-aurora.inputs.nixpkgs.follows = "aurora/nixpkgs";
  };

  outputs =
    inputs@{ self, ... }:

    let
      baseOverlays = [
        inputs.nur.overlays.default
        (import ./overlays/shared.nix { inherit inputs; })
      ];
      # custom.host (lib/host.nix) on the system, forwarded to every Home
      # Manager user. Listed last in each configuration.
      hostIdentity = host: [
        ./lib/host.nix
        { custom.host = host; }
        (
          {
            config,
            options,
            lib,
            ...
          }:
          {
            # Under `config`: a module whose top-level shape depends on
            # `options` recurses infinitely.
            config = lib.optionalAttrs (options ? home-manager) {
              home-manager.sharedModules = [
                ./lib/host.nix
                { custom.host = config.custom.host; }
              ];
            };
          }
        )
      ];
    in
    {
      nixosModules.default = {
        imports = [
          ./modules/nixos/nix-core.nix
          ./modules/nixos/locale.nix
          ./modules/nixos/bluetooth.nix
          ./modules/nixos/fonts.nix
          ./modules/nixos/kernel.nix
          ./modules/nixos/apcupsd-multi.nix
          ./modules/nixos/nix-index.nix
          ./modules/nixos/ssh-mesh.nix
          ./modules/nixos/auto-deploy.nix
          ./modules/nixos/desk.nix
        ];
      };

      darwinModules.default = {
        imports = [
          ./modules/darwin/nix-core.nix
          ./modules/darwin/system-defaults.nix
          ./modules/darwin/fonts.nix
          ./modules/darwin/nix-index.nix
          ./modules/darwin/ssh-mesh.nix
          ./modules/darwin/auto-deploy.nix
          ./modules/darwin/xcode.nix
        ];
      };

      homeManagerModules.default = {
        imports = [
          ./modules/home-manager/firefox.nix
          ./modules/home-manager/dracula.nix
          ./modules/home-manager/git.nix
          ./modules/home-manager/ssh.nix
          ./modules/home-manager/atuin.nix
          ./modules/home-manager/zsh.nix
          ./modules/home-manager/nushell.nix
          ./modules/home-manager/shell-tools.nix
          ./modules/home-manager/nvf.nix
          ./modules/home-manager/mpv
          ./modules/home-manager/starship.nix
          ./modules/home-manager/ghostty.nix
          ./modules/home-manager/claude-code.nix
          ./modules/home-manager/codex.nix
          ./modules/home-manager/opencode.nix
          ./modules/home-manager/phone-scrcpy.nix
          ./modules/home-manager/herdr
          ./modules/home-manager/hex.nix
          ./modules/home-manager/desk
          ./modules/home-manager/release-check.nix
        ];
      };

      nixosConfigurations."BrightFalls" = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          {
            nixpkgs.overlays = baseOverlays ++ [ (import ./overlays/brightfalls.nix) ];
          }
          self.nixosModules.default
          ./hosts/BrightFalls
          inputs.home-manager.nixosModules.home-manager
          {
            home-manager.backupFileExtension = "backup";
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.matteo = import ./hosts/BrightFalls/users/matteo;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.sharedModules = [
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
            ];
          }
          inputs.disko.nixosModules.disko
          ./hosts/BrightFalls/disko.nix
          inputs.agenix.nixosModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            age.secrets."brightfalls/attic-netrc".file = ./secrets/brightfalls/attic-netrc.age;
            age.secrets."openrouter.env" = {
              file = ./secrets/shared/openrouter.env.age;
              owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
            };
            # Read by the calendar-sync user service and the Quickshell panel.
            age.secrets."shared/caldav-url" = {
              file = ./secrets/shared/caldav-url.age;
              owner = "matteo";
            };
            age.secrets."shared/caldav-user" = {
              file = ./secrets/shared/caldav-user.age;
              owner = "matteo";
            };
            age.secrets."shared/caldav-password" = {
              file = ./secrets/shared/caldav-password.age;
              owner = "matteo";
            };
            # Read by desk-mqtt, which the Quickshell office panel runs.
            age.secrets."brightfalls/office-mqtt" = {
              file = ./secrets/brightfalls/office-mqtt.age;
              owner = "matteo";
            };
            # Read by desk-weather, which the Quickshell weather panel runs.
            age.secrets."shared/weather" = {
              file = ./secrets/shared/weather.age;
              owner = "matteo";
            };
          }
        ]
        ++ hostIdentity {
          name = "BrightFalls";
          class = "nixos";
          system = "x86_64-linux";
          user = "matteo";
        };
      };
      nixosConfigurations."Nexus" = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          {
            nixpkgs.overlays = baseOverlays ++ [
              (import ./overlays/nexus.nix)
            ];
          }
          self.nixosModules.default
          ./hosts/Nexus
          inputs.home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.matteo = import ./hosts/Nexus/users/matteo;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.sharedModules = [
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
            ];
          }
          inputs.agenix.nixosModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            age.secrets."nexus/disk0".file = ./secrets/nexus/disk0.age;
            age.secrets."nexus/disk1".file = ./secrets/nexus/disk1.age;
            age.secrets."nexus/disk2".file = ./secrets/nexus/disk2.age;
            age.secrets."nexus/disk3".file = ./secrets/nexus/disk3.age;
            age.secrets."nexus/disk4".file = ./secrets/nexus/disk4.age;
            age.secrets."nexus/disk5".file = ./secrets/nexus/disk5.age;
            age.secrets."nexus/disk6".file = ./secrets/nexus/disk6.age;
            age.secrets."nexus/disk7".file = ./secrets/nexus/disk7.age;
            age.secrets."nexus/disk8".file = ./secrets/nexus/disk8.age;
            age.secrets."nexus/disk9".file = ./secrets/nexus/disk9.age;
            age.secrets."nexus/attic-env".file = ./secrets/nexus/attic-env.age;
            age.secrets."nexus/attic-netrc".file = ./secrets/nexus/attic-netrc.age;
            age.secrets."nexus/janitor.env".file = ./secrets/nexus/janitor.env.age;
            age.secrets."nexus/restic-env".file = ./secrets/nexus/restic-env.age;
            age.secrets."nexus/restic-password".file = ./secrets/nexus/restic-password.age;
            age.secrets."nexus/route53-env".file = ./secrets/nexus/route53-env.age;
            age.secrets."nexus/fuel-finder".file = ./secrets/nexus/fuel-finder.age;
            age.secrets."nexus/fuel-finder-station".file = ./secrets/nexus/fuel-finder-station.age;
            age.secrets."nexus/fpnas-sync-key" = {
              file = ./secrets/nexus/fpnas-sync-key.age;
              owner = "fabrizio"; # fpnas-sync runs as fabrizio so pulled files get its ownership
              mode = "400";
            };

            age.secrets."nexus/grafana-admin-password" = {
              file = ./secrets/nexus/grafana-admin-password.age;
              owner = "grafana";
              group = "grafana";
              mode = "770";
            };
            age.secrets."nexus/grafana-secret-key" = {
              file = ./secrets/nexus/grafana-secret-key.age;
              owner = "grafana";
              group = "grafana";
              mode = "770";
            };

            age.secrets."nexus/zigbee2mqtt.env" = {
              file = ./secrets/nexus/zigbee2mqtt.env.age;
              owner = "zigbee2mqtt";
              group = "zigbee2mqtt";
              mode = "770";
            };
            age.secrets."nexus/n8n-env".file = ./secrets/nexus/n8n-env.age;
            age.secrets."nexus/ssh-mesh-ca" = {
              file = ./secrets/nexus/ssh-mesh-ca.age;
              owner = "sshca";
              group = "sshca";
              mode = "400";
            };
            age.secrets."openrouter.env" = {
              file = ./secrets/shared/openrouter.env.age;
              owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
            };
          }
        ]
        ++ hostIdentity {
          name = "Nexus";
          class = "nixos";
          system = "x86_64-linux";
          user = "matteo";
        };
      };
      nixosConfigurations."CauldronLake" = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          {
            nixpkgs.overlays = baseOverlays ++ [ (import ./overlays/cauldronlake.nix) ];
          }
          self.nixosModules.default
          ./hosts/CauldronLake
          inputs.agenix.nixosModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
          }
          inputs.home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.debora = import ./hosts/CauldronLake/users/debora;
            home-manager.users.matteo = import ./hosts/CauldronLake/users/matteo;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.sharedModules = [
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
            ];
          }
        ]
        ++ hostIdentity {
          name = "CauldronLake";
          class = "nixos";
          system = "x86_64-linux";
          user = "matteo";
        };
      };
      # Built on Aurora's own nixpkgs, not this flake's: Aurora's binary cache
      # holds the kernel, Mesa and the other packages its overlay replaces.
      nixosConfigurations."NightSprings-NixOS" = inputs.aurora.inputs.nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          # The module set of the flake the Aurora Installer writes to /etc/nixos.
          inputs.aurora.inputs.apple-silicon.nixosModules.default
          inputs.aurora.nixosModules.default
          inputs.aurora.nixosModules.image
          inputs.aurora.nixosModules.installed
          {
            nixpkgs.overlays = [
              inputs.aurora.inputs.apple-silicon.overlays.default
              inputs.aurora.overlays.default
            ]
            ++ baseOverlays;
          }
          self.nixosModules.default
          ./hosts/NightSprings-NixOS
          inputs.home-manager-aurora.nixosModules.home-manager
          {
            home-manager.backupFileExtension = "backup";
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.matteo = import ./hosts/NightSprings-NixOS/users/matteo;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.sharedModules = [
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
            ];
          }
          inputs.agenix.nixosModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            age.secrets."nightsprings-nixos/attic-netrc".file = ./secrets/nightsprings-nixos/attic-netrc.age;
            age.secrets."openrouter.env" = {
              file = ./secrets/shared/openrouter.env.age;
              owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
            };
            # Read by the calendar-sync user service and the Quickshell panel.
            age.secrets."shared/caldav-url" = {
              file = ./secrets/shared/caldav-url.age;
              owner = "matteo";
            };
            age.secrets."shared/caldav-user" = {
              file = ./secrets/shared/caldav-user.age;
              owner = "matteo";
            };
            age.secrets."shared/caldav-password" = {
              file = ./secrets/shared/caldav-password.age;
              owner = "matteo";
            };
            # Read by desk-weather, which the Quickshell weather panel runs.
            age.secrets."shared/weather" = {
              file = ./secrets/shared/weather.age;
              owner = "matteo";
            };
          }
        ]
        ++ hostIdentity {
          name = "NightSprings-NixOS";
          class = "nixos";
          system = "aarch64-linux";
          user = "matteo";
        };
      };
      #################
      # Installer ISO #
      #################
      # Local x86_64-linux impure builds only (bakes the attic netrc token);
      # deliberately absent from CI. See hosts/InstallerISO/default.nix.
      nixosConfigurations."InstallerISO" = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
          self.nixosModules.default
          ./hosts/InstallerISO
        ]
        ++ hostIdentity {
          name = "InstallerISO";
          class = "nixos";
          system = "x86_64-linux";
          user = "nixos";
        };
      };
      darwinConfigurations."NightSprings" = inputs.nix-darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        specialArgs = {
          inherit inputs;
          flake = self;
        };
        modules = [
          {
            nixpkgs.overlays = baseOverlays ++ [ (import ./overlays/nightsprings.nix) ];
          }
          self.darwinModules.default
          ./hosts/NightSprings
          inputs.mac-app-util.darwinModules.default
          inputs.home-manager.darwinModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.matteo = import ./hosts/NightSprings/users/matteo;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.backupFileExtension = "backup";
            home-manager.sharedModules = [
              inputs.mac-app-util.homeManagerModules.default
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
              self.homeManagerModules.sleepmode
              self.homeManagerModules.deskWallpaper
            ];
          }
          inputs.nix-homebrew.darwinModules.nix-homebrew
          {
            nix-homebrew = {
              enable = true;
              user = "matteo";
              taps = {
                "homebrew/homebrew-core" = inputs.homebrew-core;
                "homebrew/homebrew-cask" = inputs.homebrew-cask;
              };
              mutableTaps = false;
            };
          }
          inputs.agenix.darwinModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            age.secrets."nightsprings/attic-netrc".file = ./secrets/nightsprings/attic-netrc.age;
            age.secrets."openrouter.env" = {
              file = ./secrets/shared/openrouter.env.age;
              owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
            };
          }
        ]
        ++ hostIdentity {
          name = "NightSprings";
          class = "darwin";
          system = "aarch64-darwin";
          user = "matteo";
        };
      };
      darwinConfigurations."WorkLaptop" = inputs.nix-darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        specialArgs = {
          inherit inputs;
          flake = self;
        };
        modules = [
          {
            nixpkgs.overlays = baseOverlays ++ [ (import ./overlays/worklaptop.nix) ];
          }
          self.darwinModules.default
          ./hosts/WorkLaptop
          inputs.agenix.darwinModules.default
          {
            age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            age.secrets."worklaptop/attic-netrc".file = ./secrets/worklaptop/attic-netrc.age;
            age.secrets."openrouter.env" = {
              file = ./secrets/shared/openrouter.env.age;
              owner = "matteo.pacini"; # opencode launcher runs as the user; default root:root 0400 would block it
            };
          }
          inputs.mac-app-util.darwinModules.default
          inputs.home-manager.darwinModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users."matteo.pacini" = import ./hosts/WorkLaptop/users/matteo.pacini;
            home-manager.extraSpecialArgs = {
              inherit inputs;
            };
            home-manager.backupFileExtension = "backup";
            home-manager.sharedModules = [
              inputs.mac-app-util.homeManagerModules.default
              inputs.nvf.homeModules.default
              self.homeManagerModules.default
              self.homeManagerModules.sleepmode
              self.homeManagerModules.deskWallpaper
            ];
          }
          inputs.nix-homebrew.darwinModules.nix-homebrew
          {
            nix-homebrew = {
              enable = true;
              user = "matteo.pacini";
              taps = {
                "homebrew/homebrew-core" = inputs.homebrew-core;
                "homebrew/homebrew-cask" = inputs.homebrew-cask;
              };
              mutableTaps = false;
            };
          }
        ]
        ++ hostIdentity {
          name = "WorkLaptop";
          class = "darwin";
          system = "aarch64-darwin";
          user = "matteo.pacini";
        };
      };
      homeManagerModules = {
        sleepmode = import ./modules/home-manager/darwin/sleepmode.nix;
        deskWallpaper = import ./modules/home-manager/darwin/desk-wallpaper;
      };

      apps.aarch64-darwin.xcode-fetch = {
        type = "app";
        program = "${
          (inputs.nixpkgs.legacyPackages.aarch64-darwin.extend (
            import ./overlays/shared.nix { inherit inputs; }
          )).callPackage
            ./packages/xcode-fetch.nix
            { }
        }/bin/xcode-fetch";
      };

      checks = inputs.nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
        system:
        import ./modules/home-manager/herdr/tests { pkgs = inputs.nixpkgs.legacyPackages.${system}; }
        // import ./modules/home-manager/claude-code/tests {
          pkgs = inputs.nixpkgs.legacyPackages.${system};
        }
        // inputs.nixpkgs.lib.optionalAttrs (system == "x86_64-linux") (
          import ./modules/home-manager/desk/tests {
            pkgs = inputs.nixpkgs.legacyPackages.${system};
            homes.BrightFalls = self.nixosConfigurations.BrightFalls.config.home-manager.users.matteo;
            homes."NightSprings-NixOS" =
              self.nixosConfigurations."NightSprings-NixOS".config.home-manager.users.matteo;
          }
          // import ./modules/home-manager/herdr/tests/headless.nix {
            pkgs = inputs.nixpkgs.legacyPackages.${system};
            home = self.nixosConfigurations.Nexus.config.home-manager.users.matteo;
          }
        )
      );

      formatter = {
        x86_64-linux = inputs.nixpkgs.legacyPackages.x86_64-linux.nixfmt;
        aarch64-linux = inputs.nixpkgs.legacyPackages.aarch64-linux.nixfmt;
        aarch64-darwin = inputs.nixpkgs.legacyPackages.aarch64-darwin.nixfmt;
      };
    };
}
