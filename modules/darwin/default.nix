# The custom.* nix-darwin modules every Darwin configuration imports.
{
  imports = [
    ./nix-core.nix
    # Right after ./nix-core.nix: list options (systemPackages) merge in
    # import order.
    ../shared/nix-core-common.nix
    ./system-defaults.nix
    ./fonts.nix
    ./nix-index.nix
    ./ssh-mesh.nix
    ./auto-deploy.nix
    ./xcode.nix
  ];
}
