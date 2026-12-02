# agenix, decrypting with the host's SSH host key. Hosts declare their own
# age.secrets.
{ inputs, lib, ... }:
let
  identity.age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
in
{
  flake.modules.nixos.agenix = lib.mkMerge [
    inputs.agenix.nixosModules.default
    identity
  ];
  flake.modules.darwin.agenix = lib.mkMerge [
    inputs.agenix.darwinModules.default
    identity
  ];
}
