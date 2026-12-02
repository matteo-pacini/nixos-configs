# The overlays every host shares. A host adds its own (overlays/<host>.nix)
# after these, in its own module.
{ inputs, ... }:
let
  overlays.nixpkgs.overlays = [
    inputs.nur.overlays.default
    (import ../overlays/shared.nix { inherit inputs; })
  ];
in
{
  flake.modules.nixos.overlays = overlays;
  flake.modules.darwin.overlays = overlays;
}
