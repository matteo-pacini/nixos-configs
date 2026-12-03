# The custom.* NixOS modules every NixOS configuration imports.
{
  imports = [
    ./nix-core.nix
    # Right after ./nix-core.nix: list options (systemPackages) merge in
    # import order.
    ../shared/nix-core-common.nix
    ./locale.nix
    ./bluetooth.nix
    ./fonts.nix
    ./kernel.nix
    ./apcupsd-multi.nix
    ./nix-index.nix
    ./ssh-mesh.nix
    ./auto-deploy.nix
    ./desk.nix
  ];
}
