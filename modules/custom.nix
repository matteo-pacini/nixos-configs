# The custom.* option modules, imported whole by every host that lists
# `custom` (each is gated on its own enable option). The order is spelled out
# rather than taken from the directory walk: it is the module order, which
# list options such as environment.systemPackages and home.packages merge in.
{ modulesFor, ... }:
{
  flake.modules.nixos.custom.imports = modulesFor "nixos" [
    "locale"
    "bluetooth"
    "fonts"
    "kernel"
    "apcupsd-multi"
    "nix-index"
    "auto-deploy"
    "desk"
  ];

  flake.modules.darwin.custom.imports = modulesFor "darwin" [
    "system-defaults"
    "fonts"
    "nix-index"
    "auto-deploy"
    "xcode"
  ];

  flake.modules.homeManager.custom.imports = modulesFor "homeManager" [
    "ssh"
    "herdr"
    "desk"
  ];
}
