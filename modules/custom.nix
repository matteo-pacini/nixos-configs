# The homeManager `custom` bundle, which modules/home-manager.nix puts in
# every Home Manager user's sharedModules: the custom.* option modules that
# keep an enable option, imported for every user and gated on it.
{ modulesFor, ... }:
{
  flake.modules.homeManager.custom.imports = modulesFor "homeManager" [
    "ssh"
  ];
}
