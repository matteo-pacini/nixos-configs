# custom.host: which configuration this is, as the flake's host inventory
# lists it. The same declaration is used in NixOS, nix-darwin and every Home
# Manager user of a host; the flake sets it on the system and forwards it to
# each user. Read-only: nothing else may define it.
{ lib, ... }:
let
  inherit (lib) mkOption types;
in
{
  options.custom.host = mkOption {
    readOnly = true;
    description = "The configuration this module is evaluated in (set by the flake).";
    type = types.submodule {
      options = {
        name = mkOption {
          type = types.str;
          description = "Configuration name: the attribute under nixosConfigurations or darwinConfigurations.";
        };
        class = mkOption {
          type = types.enum [
            "nixos"
            "darwin"
          ];
          description = "The system's module class (also seen by its Home Manager users).";
        };
        system = mkOption {
          type = types.str;
          description = "The system's platform, e.g. x86_64-linux.";
        };
        user = mkOption {
          type = types.str;
          description = "The host's main user: the account per-host features configure.";
        };
      };
    };
  };
}
