# The configuration's identity, set once in lib/mk-host.nix for the system and for
# each of its Home Manager users. Read-only, so no other module can define a
# second value.
{ lib, ... }:
{
  options.custom.host = {
    name = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "Configuration name: the nixosConfigurations/darwinConfigurations attribute and the host's key in lib/ssh-mesh.nix.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "The main user's login name.";
    };
    system = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "Nix system, e.g. x86_64-linux.";
    };
  };
}
