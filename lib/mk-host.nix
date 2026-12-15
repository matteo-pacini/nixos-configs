# Builds the configuration in hosts/<name>: a NixOS system, or a nix-darwin one
# when system ends in -darwin. The wiring every host shares lives here:
# identity (custom.host), overlays, the custom.* modules, agenix, Home Manager
# and, on macOS, the main user's account, the platform, the configuration
# revision, mac-app-util and nix-homebrew. Everything else, secrets included,
# is in the host's directory.
#
# Module order is part of the result: list options (systemPackages, overlays,
# home.packages) merge in import order. Changing the order below, or a host's
# agenixFirst, can change what a host builds.
{ inputs, self }:
{
  name,
  system,
  # The main user: custom.host.user and, on macOS, system.primaryUser and
  # nix-homebrew's user.
  user ? "matteo",
  # Home Manager users, each imported from hosts/<name>/users/<user>.
  homeUsers ? [ user ],
  # Also the nixpkgs registry entry and nix-path (custom.nix-core.nixpkgs).
  nixpkgs ? inputs.nixpkgs,
  home-manager ? inputs.home-manager,
  # Modules placed before everything else.
  extraModules ? [ ],
  # Overlays placed before the shared ones.
  extraOverlays ? [ ],
  # Import agenix before Home Manager rather than last.
  agenixFirst ? false,
}:
let
  inherit (nixpkgs) lib;
  isDarwin = lib.hasSuffix "-darwin" system;
  class = if isDarwin then "darwin" else "nixos";
  hostDir = ../hosts + "/${name}";
  hostOverlay = ../overlays + "/${lib.toLower name}.nix";

  # custom.host for the configuration and every one of its Home Manager users.
  identity = {
    imports = [ ./host.nix ];
    custom.host = { inherit name user system; };
  };

  # A host with an ageKey in the mesh data has its post-quantum identity at
  # /etc/agenix/host-pq.key; files encrypted to that key decrypt only with it.
  hasPqIdentity = (import ./ssh-mesh.nix).hosts.${name} ? ageKey;

  agenix = [
    inputs.agenix.${class + "Modules"}.default
    {
      age.identityPaths = lib.optional hasPqIdentity "/etc/agenix/host-pq.key" ++ [
        "/etc/ssh/ssh_host_ed25519_key"
      ];
    }
  ];

  homeManager = [
    home-manager.${class + "Modules"}.home-manager
    {
      home-manager.useGlobalPkgs = true;
      home-manager.useUserPackages = true;
      home-manager.users = lib.genAttrs homeUsers (u: import (hostDir + "/users/${u}"));
      home-manager.extraSpecialArgs = {
        inherit inputs;
      };
      home-manager.sharedModules =
        lib.optional isDarwin inputs.mac-app-util.homeManagerModules.default
        ++ [
          inputs.nvf.homeModules.default
          ../modules/home-manager
        ]
        ++ lib.optionals isDarwin [
          ../modules/home-manager/darwin/sleepmode.nix
          ../modules/home-manager/darwin/desk-wallpaper
        ];
    }
  ];

  darwinApps = {
    host = {
      system.primaryUser = user;
      users.users.${user} = {
        home = "/Users/${user}";
        # Required after home-manager commit a521eab added home.uid option.
        # The nix-darwin integration unconditionally accesses users.users.<name>.uid
        # which fails if not set. See: https://github.com/nix-community/home-manager/commit/a521eab
        # 501 is the first account macOS creates, the main user on every Mac here.
        uid = 501;
      };
      nixpkgs.hostPlatform = system;
      system.configurationRevision = self.rev or self.dirtyRev or null;
    };
    before = [ inputs.mac-app-util.darwinModules.default ];
    after = [
      inputs.nix-homebrew.darwinModules.nix-homebrew
      {
        nix-homebrew = {
          enable = true;
          inherit user;
          taps = {
            "homebrew/homebrew-core" = inputs.homebrew-core;
            "homebrew/homebrew-cask" = inputs.homebrew-cask;
          };
          mutableTaps = false;
        };
      }
    ];
  };
in
(if isDarwin then inputs.nix-darwin.lib.darwinSystem else nixpkgs.lib.nixosSystem) {
  inherit system;
  specialArgs = {
    inherit inputs;
  };
  modules =
    extraModules
    ++ [
      {
        nixpkgs.overlays =
          extraOverlays
          ++ [
            inputs.nur.overlays.default
            # pkgs.atticus-client for the cache wrappers in modules/shared. Also
            # replaces attic-client and attic-server, so no host carries attic.
            inputs.atticus.overlays.default
            (import ../overlays/shared.nix { inherit inputs; })
          ]
          ++ lib.optional (builtins.pathExists hostOverlay) (import hostOverlay);
      }
      ../modules/${class}
      hostDir
    ]
    ++ lib.optional isDarwin darwinApps.host
    ++ [
      {
        imports = [ identity ];
        home-manager.sharedModules = [ identity ];
        custom.nix-core.nixpkgs = nixpkgs;
      }
    ]
    ++ lib.optionals agenixFirst agenix
    ++ lib.optionals isDarwin darwinApps.before
    ++ homeManager
    ++ lib.optionals isDarwin darwinApps.after
    ++ lib.optionals (!agenixFirst) agenix;
}
