{
  flake.modules.nixos.nix-index =
    {
      config,
      lib,
      inputs,
      ...
    }:
    {
      imports = [ inputs.nix-index-database.nixosModules.nix-index ];

      options.custom.nix-index.comma = lib.mkEnableOption "comma (`,` run-without-installing) wrapper backed by the prebuilt index";

      # `programs.command-not-found.enable` is force-disabled because nixpkgs auto-enables it via
      # `pathExists dbPath`, and on flake systems that path doesn't exist at eval time, causing
      # both an assertion conflict with nix-index's shell integration and a path-coercion error.
      config = {
        programs.nix-index-database.enable = true;
        programs.nix-index-database.comma.enable = config.custom.nix-index.comma;
        programs.command-not-found.enable = lib.mkForce false;
      };
    };

  flake.modules.darwin.nix-index =
    {
      config,
      lib,
      inputs,
      ...
    }:
    {
      imports = [ inputs.nix-index-database.darwinModules.nix-index ];

      options.custom.nix-index.comma = lib.mkEnableOption "comma (`,` run-without-installing) wrapper backed by the prebuilt index";

      config = {
        programs.nix-index.enable = true;
        programs.nix-index-database.comma.enable = config.custom.nix-index.comma;
      };
    };
}
