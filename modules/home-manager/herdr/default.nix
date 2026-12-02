{
  flake.modules.homeManager.herdr =
    { lib, ... }:
    {
      imports = [
        ./core.nix
        ./agent-labels.nix
        ./workbench.nix
      ];

      options.custom.herdr = {
        desktop = lib.mkEnableOption "the Herdr desktop app";
      };
    };
}
