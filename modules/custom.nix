# The `custom` bundle each host lists. Only the Home Manager one has members:
# the custom.* option modules every Home Manager user imports, gated on their
# own enable options. The order is spelled out rather than taken from the
# directory walk: it is the module order, which list options such as
# home.packages merge in. The nixos and darwin bundles are empty; their
# features are listed by the hosts themselves.
{ modulesFor, ... }:
{
  flake.modules.nixos.custom = { };

  flake.modules.darwin.custom = { };

  flake.modules.homeManager.custom.imports = modulesFor "homeManager" [
    "ssh"
  ];
}
