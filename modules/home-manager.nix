# Home Manager inside the system configuration (HM modules read osConfig),
# with the homeManager `custom` bundle (modules/custom.nix) in every user.
# Hosts set home-manager.users themselves.
#
# Upstream modules are separate definitions (mkMerge), not `imports` entries,
# so they keep the import depth they would have in a plain modules list (see
# moduleDefs in lib/flake-options.nix).
{
  inputs,
  lib,
  modulesFor,
  ...
}:
let
  wiring = sharedModules: {
    home-manager.useGlobalPkgs = true;
    home-manager.useUserPackages = true;
    home-manager.extraSpecialArgs = { inherit inputs; };
    home-manager.sharedModules = sharedModules;
  };
  nixos = wiring ([ inputs.nvf.homeModules.default ] ++ modulesFor "homeManager" [ "custom" ]);
in
{
  flake.modules.nixos.home-manager = lib.mkMerge [
    inputs.home-manager.nixosModules.home-manager
    nixos
  ];
  # NightSprings-NixOS: HM pinned to Aurora's nixpkgs (see flake.nix inputs).
  flake.modules.nixos.home-manager-aurora = lib.mkMerge [
    inputs.home-manager-aurora.nixosModules.home-manager
    nixos
  ];
  flake.modules.darwin.home-manager = lib.mkMerge [
    inputs.home-manager.darwinModules.home-manager
    (wiring (
      [
        inputs.mac-app-util.homeManagerModules.default
        inputs.nvf.homeModules.default
      ]
      ++ modulesFor "homeManager" [
        "custom"
        "sleepmode"
        "desk-wallpaper"
      ]
    ))
  ];
}
