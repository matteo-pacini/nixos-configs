# Flake outputs that are not configurations: checks, apps and the formatter.
# Check names are CI attribute paths (.github/workflows/pr-build.yml).
{ inputs, config, ... }:
let
  inherit (inputs.nixpkgs) lib legacyPackages;
  nixos = config.flake.nixosConfigurations;
in
{
  flake.apps.aarch64-darwin.xcode-fetch = {
    type = "app";
    program = "${
      (legacyPackages.aarch64-darwin.extend (import ../overlays/shared.nix { inherit inputs; }))
      .callPackage
        ../packages/xcode-fetch.nix
        { }
    }/bin/xcode-fetch";
  };

  flake.checks = lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
    system:
    let
      pkgs = legacyPackages.${system};
    in
    import ./home-manager/herdr/tests { inherit pkgs; }
    // import ./home-manager/claude-code/tests { inherit pkgs; }
    // lib.optionalAttrs (system == "x86_64-linux") (
      import ./home-manager/desk/tests {
        inherit pkgs;
        homes.BrightFalls = nixos.BrightFalls.config.home-manager.users.matteo;
        homes."NightSprings-NixOS" = nixos."NightSprings-NixOS".config.home-manager.users.matteo;
      }
      // import ./home-manager/herdr/tests/headless.nix {
        inherit pkgs;
        home = nixos.Nexus.config.home-manager.users.matteo;
      }
    )
  );

  flake.formatter = lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
    system: legacyPackages.${system}.nixfmt
  );
}
