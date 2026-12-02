# Fira Code (Nerd Font) and the fonts other features add through
# custom.fonts.extraPackages.
let
  options =
    { lib, ... }:
    {
      options.custom.fonts.extraPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = [ ];
        description = "Additional font packages to install";
      };
    };
in
{
  flake.modules.nixos.fonts =
    { config, pkgs, ... }:
    {
      imports = [ options ];

      fonts.fontconfig.enable = true;
      fonts.fontDir.enable = true;
      fonts.packages = [ pkgs.nerd-fonts.fira-code ] ++ config.custom.fonts.extraPackages;
    };

  flake.modules.darwin.fonts =
    { config, pkgs, ... }:
    {
      imports = [ options ];

      fonts.packages = [ pkgs.nerd-fonts.fira-code ] ++ config.custom.fonts.extraPackages;
    };
}
