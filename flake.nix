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
    hex.url = "github:anomalyco/hex/v3.8.1";
    # Must share the system's glibc: Mesa's Vulkan drivers load into Hex's
    # process, and an older glibc leaves it with no GPU adapter.
    hex.inputs.nixpkgs.follows = "nixpkgs";
    hex.inputs.home-manager.follows = "home-manager";
    # Nexus's binary cache server. Pinned so `nix flake update` leaves it
    # alone: a new atticusd may migrate the cache's database one way, so bump
    # it by hand after reading what changed.
    # Re-pin to the release v2026.12.13 once it is tagged, by the tag's commit
    # (as now, not the tag name, which can move); main at 15d8fe80 until then.
    # WAIT-FOR manual: https://github.com/matteo-pacini/atticus/releases/tag/v2026.12.13 (checked 2026-12-13)
    atticus.url = "github:matteo-pacini/atticus/15d8fe804fa1f5ce6894033cf7dba0cf8085190b";
    atticus.inputs.nixpkgs.follows = "nixpkgs";
    # Only used by atticus's own checks; following avoids a second nixpkgs in the lock.
    atticus.inputs.nixpkgs-stable.follows = "nixpkgs";
    # NightSprings (Aurora NixOS). No nixpkgs follows: the host is built on
    # Aurora's own pin, which its binary cache matches. Pinned to a
    # channel-testing commit so `nix flake update` leaves it alone: it carries
    # the boot chain, so bump it by hand after reading what changed.
    aurora.url = "github:aurora-silicon/nixos-aurora/fd6219cd121d77ac0e23dbfe52299d712df90dc1";
    # Home Manager for NightSprings-NixOS only, on Aurora's hand-pinned 26.11
    # nixpkgs. HM master is at 27.05 and may use what 26.11 lacks, so this
    # tracks the HM release branch matching Aurora's nixpkgs: move it with
    # an `aurora` bump that changes Aurora's release.
    home-manager-aurora.url = "github:nix-community/home-manager/release-26.11";
    home-manager-aurora.inputs.nixpkgs.follows = "aurora/nixpkgs";
  };

  outputs =
    inputs@{ self, ... }:

    let
      mkHost = import ./lib/mk-host.nix { inherit inputs self; };
      deskVM = import ./lib/desk-vm.nix { inherit inputs self; };
    in
    {
      nixosConfigurations."BrightFalls" = mkHost {
        name = "BrightFalls";
        system = "x86_64-linux";
        extraModules = [ inputs.disko.nixosModules.disko ];
      };
      nixosConfigurations."Nexus" = mkHost {
        name = "Nexus";
        system = "x86_64-linux";
        # Only the module: atticus's nixosModules.atticusd also applies its
        # overlay, which replaces nixpkgs' attic-client (attic-push-closure).
        extraModules = [ "${inputs.atticus}/nixos/atticusd.nix" ];
      };
      nixosConfigurations."CauldronLake" = mkHost {
        name = "CauldronLake";
        system = "x86_64-linux";
        homeUsers = [
          "debora"
          "matteo"
        ];
        agenixFirst = true;
      };
      # Built on Aurora's own nixpkgs, not this flake's: Aurora's binary cache
      # holds the kernel, Mesa and the other packages its overlay replaces.
      nixosConfigurations."NightSprings-NixOS" = mkHost {
        name = "NightSprings-NixOS";
        system = "aarch64-linux";
        nixpkgs = inputs.aurora.inputs.nixpkgs;
        home-manager = inputs.home-manager-aurora;
        # The module set of the flake the Aurora Installer writes to /etc/nixos.
        extraModules = [
          inputs.aurora.inputs.apple-silicon.nixosModules.default
          inputs.aurora.nixosModules.default
          inputs.aurora.nixosModules.image
          inputs.aurora.nixosModules.installed
        ];
        extraOverlays = [
          inputs.aurora.inputs.apple-silicon.overlays.default
          inputs.aurora.overlays.default
        ];
      };
      #################
      # Installer ISO #
      #################
      # Local x86_64-linux impure builds only (bakes the attic netrc token);
      # deliberately absent from CI. See hosts/InstallerISO/default.nix.
      # No Home Manager, agenix or overlays, so not built with mkHost.
      nixosConfigurations."InstallerISO" = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
          ./modules/nixos
          ./hosts/InstallerISO
        ];
      };
      darwinConfigurations."NightSprings" = mkHost {
        name = "NightSprings";
        system = "aarch64-darwin";
      };
      darwinConfigurations."WorkLaptop" = mkHost {
        name = "WorkLaptop";
        system = "aarch64-darwin";
        user = "matteo.pacini";
        agenixFirst = true;
      };

      apps.aarch64-darwin.xcode-fetch = {
        type = "app";
        program = "${
          inputs.nixpkgs.legacyPackages.aarch64-darwin.callPackage ./packages/xcode-fetch.nix { }
        }/bin/xcode-fetch";
      };

      # The desk of a desk host in a headless VM, on fake data:
      # nix run .#desk-vm -- --help. Not in checks or CI: it needs KVM, and
      # desk-vm-eval in the desk's checks evaluates it.
      apps.x86_64-linux.desk-vm = {
        type = "app";
        program = "${deskVM.launcher}/bin/desk-vm";
      };
      legacyPackages.x86_64-linux.desk-vm = deskVM.vms;

      checks = inputs.nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
        system:
        import ./modules/home-manager/herdr/tests { pkgs = inputs.nixpkgs.legacyPackages.${system}; }
        // import ./modules/home-manager/claude-code/tests {
          pkgs = inputs.nixpkgs.legacyPackages.${system};
        }
        // import ./tests/repo {
          pkgs = inputs.nixpkgs.legacyPackages.${system};
          src = self;
        }
        // inputs.nixpkgs.lib.optionalAttrs (system == "x86_64-linux") (
          import ./modules/home-manager/desk/tests {
            pkgs = inputs.nixpkgs.legacyPackages.${system};
            homes.BrightFalls = self.nixosConfigurations.BrightFalls.config.home-manager.users.matteo;
            systems.BrightFalls = self.nixosConfigurations.BrightFalls;
            homes."NightSprings-NixOS" =
              self.nixosConfigurations."NightSprings-NixOS".config.home-manager.users.matteo;
            deskOptions =
              (self.nixosConfigurations.BrightFalls.options.home-manager.users.type.getSubOptions [ ])
              .custom.desk;
            deskVMs = deskVM.vms;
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
